package api_test

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/api"
	cardmocks "github.com/hubloo/hubloo/internal/card/mocks"
	directorymocks "github.com/hubloo/hubloo/internal/directory/mocks"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/identity/local"
	"github.com/hubloo/hubloo/internal/identity/signed"
	importermocks "github.com/hubloo/hubloo/internal/importer/mocks"
	inspectormocks "github.com/hubloo/hubloo/internal/inspector/mocks"
	"github.com/hubloo/hubloo/internal/machine/mocks"
	modulemocks "github.com/hubloo/hubloo/internal/module/mocks"
	projectmocks "github.com/hubloo/hubloo/internal/project/mocks"
	searchmocks "github.com/hubloo/hubloo/internal/search/mocks"
	sessionmocks "github.com/hubloo/hubloo/internal/sessionservice/mocks"
	streammocks "github.com/hubloo/hubloo/internal/stream/mocks"
	runmocks "github.com/hubloo/hubloo/internal/taskrunservice/mocks"
	taskmocks "github.com/hubloo/hubloo/internal/taskservice/mocks"
	toolmocks "github.com/hubloo/hubloo/internal/tool/mocks"
	"github.com/hubloo/hubloo/internal/user"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// addKeyVector is the proof of a new key of testdata/remote-vectors.json.
type addKeyVector struct {
	machineID string
	userID    string
	publicKey []byte
	keyID     string
	proof     []byte
}

func loadAddKey(t *testing.T) addKeyVector {
	t.Helper()
	raw, err := os.ReadFile("../../testdata/remote-vectors.json")
	require.NoError(t, err)
	var v struct {
		MachineID    string `json:"machine_id"`
		NewPersonKey struct {
			PublicKey string `json:"public_key"`
			KeyID     string `json:"key_id"`
		} `json:"new_person_key"`
		AddKey struct {
			UserID string `json:"user_id"`
			KeyID  string `json:"key_id"`
			Proof  string `json:"proof"`
		} `json:"add_key"`
	}
	require.NoError(t, json.Unmarshal(raw, &v))
	public, err := base64.StdEncoding.DecodeString(v.NewPersonKey.PublicKey)
	require.NoError(t, err)
	proof, err := base64.StdEncoding.DecodeString(v.AddKey.Proof)
	require.NoError(t, err)
	require.Equal(t, v.NewPersonKey.KeyID, v.AddKey.KeyID)
	return addKeyVector{machineID: v.MachineID, userID: v.AddKey.UserID, publicKey: public, keyID: v.AddKey.KeyID, proof: proof}
}

// keysAPI is the handler of the API with the doubles the routes of the keys use.
type keysAPI struct {
	keys     *usermocks.KeyRepository
	machines *mocks.MachineService
	events   *streammocks.Stream
	handler  http.Handler
}

func newKeysAPI(t *testing.T, userID string) keysAPI {
	t.Helper()
	a := keysAPI{keys: usermocks.NewKeyRepository(t), machines: mocks.NewMachineService(t), events: streammocks.NewStream(t)}
	a.handler = api.NewHandler(a.machines, toolmocks.NewTools(t), a.events, searchmocks.NewSearchIndex(t), local.New(identity.FixedUser(userID)),
		projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), sessionmocks.NewSessionService(t), modulemocks.NewRunner(t),
		inspectormocks.NewInspector(t), importermocks.NewService(t), directorymocks.NewDisk(t), a.keys, cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
	return a
}

func (a keysAPI) serve(t *testing.T, method, target string, body proto.Message) *httptest.ResponseRecorder {
	t.Helper()
	var reader *bytes.Reader
	if body != nil {
		data, err := proto.Marshal(body)
		require.NoError(t, err)
		reader = bytes.NewReader(data)
	} else {
		reader = bytes.NewReader(nil)
	}
	req := httptest.NewRequestWithContext(t.Context(), method, target, reader)
	req.Header.Set("Content-Type", api.ContentTypeProtobuf)
	req.Header.Set("Accept", api.ContentTypeProtobuf)
	rec := httptest.NewRecorder()
	a.handler.ServeHTTP(rec, req)
	return rec
}

func protoError(t *testing.T, rec *httptest.ResponseRecorder) string {
	t.Helper()
	var got hubloov1.Error
	require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got), rec.Body.String())
	return got.GetCode()
}

// newKey returns the DER of a new P-256 public key and the proof of its possession by userID on
// machineID.
func newKey(t *testing.T, machineID, userID string) ([]byte, []byte) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	public, err := p256.MarshalPublicKey(&key.PublicKey)
	require.NoError(t, err)
	keyID, err := p256.KeyID(public)
	require.NoError(t, err)
	digest := sha256.Sum256([]byte("hubloo-add-key-v1" + machineID + userID + keyID))
	proof, err := p256.Sign(key, digest[:])
	require.NoError(t, err)
	return public, proof
}

var keyCreated = time.Date(2026, 12, 3, 12, 0, 0, 0, time.UTC)

func TestListKeysAnswersTheKeysOfThePerson(t *testing.T) {
	a := newKeysAPI(t, owner)
	used := keyCreated.Add(time.Hour)
	a.keys.EXPECT().List(mock.Anything, owner).Return([]*user.Key{
		{ID: "k1", UserID: owner, PublicKey: []byte{1}, CreateTime: keyCreated, LastUsedTime: used},
		{ID: "k2", UserID: owner, PublicKey: []byte{2}, CreateTime: keyCreated},
	}, nil)

	rec := a.serve(t, http.MethodGet, "/v1/keys", nil)

	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	var got hubloov1.ListKeysResponse
	require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got))
	require.Len(t, got.GetKeys(), 2)
	assert.Equal(t, "k1", got.GetKeys()[0].GetKeyId())
	assert.Equal(t, []byte{1}, got.GetKeys()[0].GetPublicKey())
	assert.Equal(t, keyCreated, got.GetKeys()[0].GetCreateTime().AsTime())
	assert.Equal(t, used, got.GetKeys()[0].GetLastUsedTime().AsTime())
	assert.Equal(t, "k2", got.GetKeys()[1].GetKeyId())
	assert.Nil(t, got.GetKeys()[1].GetLastUsedTime(), "never used")
}

func TestListKeysAnswersAnEmptyListAsJSON(t *testing.T) {
	a := newKeysAPI(t, owner)
	a.keys.EXPECT().List(mock.Anything, owner).Return(nil, nil)
	req := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/keys", nil)
	rec := httptest.NewRecorder()

	a.handler.ServeHTTP(rec, req)

	require.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.ListKeysResponse
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
	assert.Empty(t, got.GetKeys())
}

func TestAddKeyRegistersTheKeyOfTheVector(t *testing.T) {
	v := loadAddKey(t)
	a := newKeysAPI(t, v.userID)
	a.machines.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Id: v.machineID}, nil)
	a.keys.EXPECT().Add(mock.Anything, v.userID, v.publicKey).
		Return(&user.Key{ID: v.keyID, UserID: v.userID, PublicKey: v.publicKey, CreateTime: keyCreated}, nil)

	rec := a.serve(t, http.MethodPost, "/v1/keys", &hubloov1.AddKeyRequest{PublicKey: v.publicKey, Proof: v.proof})

	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	var got hubloov1.AddKeyResponse
	require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got))
	assert.Equal(t, v.keyID, got.GetKey().GetKeyId())
	assert.Equal(t, v.publicKey, got.GetKey().GetPublicKey())
	assert.Equal(t, keyCreated, got.GetKey().GetCreateTime().AsTime())
}

func TestAddKeyAnswersAKeyThePersonHoldsAsItIs(t *testing.T) {
	public, proof := newKey(t, "mch_01", owner)
	keyID, err := p256.KeyID(public)
	require.NoError(t, err)
	a := newKeysAPI(t, owner)
	a.machines.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Id: "mch_01"}, nil)
	held := &user.Key{ID: keyID, UserID: owner, PublicKey: public, CreateTime: keyCreated, LastUsedTime: keyCreated.Add(time.Minute)}
	a.keys.EXPECT().Add(mock.Anything, owner, public).Return(held, nil)
	body, err := protojson.Marshal(&hubloov1.AddKeyRequest{PublicKey: public, Proof: proof})
	require.NoError(t, err)
	req := httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/keys", bytes.NewReader(body))
	rec := httptest.NewRecorder()

	a.handler.ServeHTTP(rec, req)

	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	var got hubloov1.AddKeyResponse
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
	assert.Equal(t, keyID, got.GetKey().GetKeyId())
	assert.Equal(t, held.LastUsedTime, got.GetKey().GetLastUsedTime().AsTime())
}

func TestAddKeyRefusesAProofThatDoesNotHold(t *testing.T) {
	v := loadAddKey(t)
	_, otherProof := newKey(t, v.machineID, v.userID)

	for name, c := range map[string]struct {
		userID, machineID string
		proof             []byte
	}{
		"for another person":  {userID: "usr_other", machineID: v.machineID, proof: v.proof},
		"for another machine": {userID: v.userID, machineID: "mch_other", proof: v.proof},
		"by another key":      {userID: v.userID, machineID: v.machineID, proof: otherProof},
		"empty":               {userID: v.userID, machineID: v.machineID},
	} {
		a := newKeysAPI(t, c.userID)
		a.machines.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Id: c.machineID}, nil)

		rec := a.serve(t, http.MethodPost, "/v1/keys", &hubloov1.AddKeyRequest{PublicKey: v.publicKey, Proof: c.proof})

		assert.Equal(t, http.StatusBadRequest, rec.Code, name)
		assert.Equal(t, "INVALID_ARGUMENT", protoError(t, rec), name)
	}
}

func TestAddKeyRefusesWhatIsNotAP256Key(t *testing.T) {
	p384, err := ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	require.NoError(t, err)
	notP256, err := x509.MarshalPKIXPublicKey(&p384.PublicKey)
	require.NoError(t, err)

	for _, public := range [][]byte{notP256, []byte("not a key"), nil} {
		a := newKeysAPI(t, owner)

		rec := a.serve(t, http.MethodPost, "/v1/keys", &hubloov1.AddKeyRequest{PublicKey: public, Proof: make([]byte, 64)})

		assert.Equal(t, http.StatusBadRequest, rec.Code)
		assert.Equal(t, "INVALID_ARGUMENT", protoError(t, rec))
	}
}

func TestAddKeyRefusesAKeyInAnotherEncodingThanItsStandardOne(t *testing.T) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	standard, err := p256.MarshalPublicKey(&key.PublicKey)
	require.NoError(t, err)
	// An element appended inside the outer SEQUENCE: the parsers of ASN.1 still read the key.
	other := append(append([]byte{0x30, byte(len(standard))}, standard[2:]...), 0x05, 0x00)
	_, err = x509.ParsePKIXPublicKey(other)
	require.NoError(t, err)
	sum := sha256.Sum256(other)
	digest := sha256.Sum256([]byte("hubloo-add-key-v1" + "mch_01" + owner + base64.RawURLEncoding.EncodeToString(sum[:])))
	proof, err := p256.Sign(key, digest[:])
	require.NoError(t, err)
	a := newKeysAPI(t, owner)

	rec := a.serve(t, http.MethodPost, "/v1/keys", &hubloov1.AddKeyRequest{PublicKey: other, Proof: proof})

	assert.Equal(t, http.StatusBadRequest, rec.Code)
	assert.Equal(t, "INVALID_ARGUMENT", protoError(t, rec))
}

// The network listener caps a body at the 24 MiB the signed identity reads: the largest body of the
// API, a message with its images, must fit within.
func TestTheLargestBodyOfTheAPIIsTheOneTheSignedIdentityReads(t *testing.T) {
	assert.Equal(t, signed.MaxBody, api.MaxMessageBody)
}

func TestAddKeyRefusesABodyThatIsNoRequest(t *testing.T) {
	a := newKeysAPI(t, owner)
	req := httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/keys", bytes.NewReader([]byte(`{"public_key":`)))
	rec := httptest.NewRecorder()

	a.handler.ServeHTTP(rec, req)

	assert.Equal(t, http.StatusBadRequest, rec.Code)
	assert.Equal(t, "INVALID_ARGUMENT", errorCode(t, rec))
}

func TestAddKeyAnswersTheFailuresOfTheRegistration(t *testing.T) {
	public, proof := newKey(t, "mch_01", owner)

	for _, c := range []struct {
		err    error
		status int
		code   string
	}{
		{err: user.ErrKeyExists, status: http.StatusConflict, code: "KEY_EXISTS"},
		{err: user.ErrNotFound, status: http.StatusNotFound, code: "USER_NOT_FOUND"},
		{err: errors.New("disk"), status: http.StatusInternalServerError, code: "INTERNAL"},
	} {
		a := newKeysAPI(t, owner)
		a.machines.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Id: "mch_01"}, nil)
		a.keys.EXPECT().Add(mock.Anything, owner, public).Return(nil, c.err)

		rec := a.serve(t, http.MethodPost, "/v1/keys", &hubloov1.AddKeyRequest{PublicKey: public, Proof: proof})

		assert.Equal(t, c.status, rec.Code, c.err)
		assert.Equal(t, c.code, protoError(t, rec), c.err)
	}
}

func TestAddKeyFailsWhenTheMachineCannotBeRead(t *testing.T) {
	public, proof := newKey(t, "mch_01", owner)
	a := newKeysAPI(t, owner)
	a.machines.EXPECT().Get(mock.Anything).Return(nil, errors.New("disk"))

	rec := a.serve(t, http.MethodPost, "/v1/keys", &hubloov1.AddKeyRequest{PublicKey: public, Proof: proof})

	assert.Equal(t, http.StatusInternalServerError, rec.Code)
}

func TestRevokeKeyRevokesAndClosesTheStreamsOfThePerson(t *testing.T) {
	a := newKeysAPI(t, owner)
	revoked := a.keys.EXPECT().Revoke(mock.Anything, owner, "k1").Return(nil).Call
	a.events.EXPECT().Disconnect(owner).Return().NotBefore(revoked)

	rec := a.serve(t, http.MethodDelete, "/v1/keys/k1", nil)

	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	var got hubloov1.RevokeKeyResponse
	require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got))
}

func TestRevokeKeyAnswersTheFailuresOfTheRevocation(t *testing.T) {
	for _, c := range []struct {
		err    error
		status int
		code   string
	}{
		{err: user.ErrKeyNotFound, status: http.StatusNotFound, code: "KEY_NOT_FOUND"},
		{err: user.ErrLastKey, status: http.StatusConflict, code: "LAST_KEY"},
		{err: errors.New("disk"), status: http.StatusInternalServerError, code: "INTERNAL"},
	} {
		a := newKeysAPI(t, owner)
		a.keys.EXPECT().Revoke(mock.Anything, owner, "k1").Return(c.err)

		rec := a.serve(t, http.MethodDelete, "/v1/keys/k1", nil)

		assert.Equal(t, c.status, rec.Code, c.err)
		assert.Equal(t, c.code, protoError(t, rec), c.err)
	}
}

func TestTheRoutesOfTheKeysFailWhenTheKeysCannotBeListed(t *testing.T) {
	a := newKeysAPI(t, owner)
	a.keys.EXPECT().List(mock.Anything, owner).Return(nil, errors.New("disk"))

	rec := a.serve(t, http.MethodGet, "/v1/keys", nil)

	assert.Equal(t, http.StatusInternalServerError, rec.Code)
	assert.Equal(t, "INTERNAL", protoError(t, rec))
}

func TestTheRoutesOfTheKeysRefuseARequestWithoutAPerson(t *testing.T) {
	for _, route := range []struct{ method, target string }{
		{http.MethodGet, "/v1/keys"}, {http.MethodPost, "/v1/keys"}, {http.MethodDelete, "/v1/keys/k1"},
	} {
		a := newKeysAPI(t, "")

		rec := a.serve(t, route.method, route.target, nil)

		assert.Equal(t, http.StatusUnauthorized, rec.Code, route)
		assert.Equal(t, "UNAUTHENTICATED", protoError(t, rec), route)
	}
}
