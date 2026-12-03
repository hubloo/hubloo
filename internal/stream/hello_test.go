package stream_test

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/coder/websocket"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/encoding/protojson"

	"github.com/hubloo/hubloo/internal/config"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/machine/mocks"
	serverkeyfile "github.com/hubloo/hubloo/internal/serverkey/file"
	"github.com/hubloo/hubloo/internal/stream"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// dialChallenge opens a stream of the user with the challenge header given its values, and returns
// the connection, or the answer that refused it.
func (f *fixture) dialChallenge(userID string, challenges ...string) (*client, *http.Response) {
	f.t.Helper()
	header := http.Header{"X-User": []string{userID}}
	for _, challenge := range challenges {
		header.Add(stream.ChallengeHeader, challenge)
	}
	ws, resp, err := websocket.Dial(f.t.Context(), "ws"+strings.TrimPrefix(f.server.URL, "http"), &websocket.DialOptions{
		HTTPHeader: header,
	})
	if err != nil {
		require.NotNil(f.t, resp, "refused with an answer: %v", err)
		f.t.Cleanup(func() { _ = resp.Body.Close() })
		return nil, resp
	}
	if resp.Body != nil {
		_ = resp.Body.Close()
	}
	f.t.Cleanup(func() { _ = ws.CloseNow() })
	return &client{t: f.t, ws: ws}, nil
}

func TestHelloProvesTheServiceForTheChallengeOfTheClient(t *testing.T) {
	challenge := make([]byte, stream.ChallengeSize)
	challenge[0] = 7
	machines := mocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(studio, nil)
	machines.EXPECT().Prove(mock.Anything, challenge).Return([]byte("proof"), nil)
	f := serve(t, setup{machines: machines})
	c, refused := f.dialChallenge("usr_a", base64.RawURLEncoding.EncodeToString(challenge))
	require.Nil(t, refused)

	hello := c.next().GetHello()

	require.NotNil(t, hello)
	assert.Equal(t, []byte("proof"), hello.GetServerProof())
	assert.Equal(t, studio.GetId(), hello.GetMachine().GetId())
}

func TestHelloWithoutAChallengeCarriesNoProof(t *testing.T) {
	machines := mocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(studio, nil)
	f := serve(t, setup{machines: machines})

	_, hello := f.connect("usr_a")

	assert.Empty(t, hello.GetServerProof())
}

func TestAMalformedChallengeIsRefusedBeforeTheStreamOpens(t *testing.T) {
	machines := mocks.NewMachineService(t)
	f := serve(t, setup{machines: machines})
	short := base64.RawURLEncoding.EncodeToString(make([]byte, stream.ChallengeSize-1))
	long := base64.RawURLEncoding.EncodeToString(make([]byte, stream.ChallengeSize+1))
	valid := base64.RawURLEncoding.EncodeToString(make([]byte, stream.ChallengeSize))
	standard := base64.StdEncoding.EncodeToString([]byte(strings.Repeat("\xfb", stream.ChallengeSize)))

	for name, challenges := range map[string][]string{
		"empty":           {""},
		"too short":       {short},
		"too long":        {long},
		"not base64":      {"!!!"},
		"standard base64": {standard},
		"padded":          {base64.URLEncoding.EncodeToString(make([]byte, stream.ChallengeSize))},
		"two challenges":  {valid, valid},
	} {
		c, refused := f.dialChallenge("usr_a", challenges...)

		require.Nil(t, c, name)
		assert.Equal(t, http.StatusBadRequest, refused.StatusCode, name)
		body, err := io.ReadAll(refused.Body)
		require.NoError(t, err)
		var envelope hubloov1.Error
		require.NoError(t, protojson.Unmarshal(body, &envelope), name)
		assert.Equal(t, "INVALID_ARGUMENT", envelope.GetCode(), name)
		assert.Equal(t, "Hubloo-Challenge is not one value of 32 bytes in base64url without padding", envelope.GetMessage(), name)
	}
}

func TestAChallengeIsNotReadForARequestWithoutAUser(t *testing.T) {
	f := serve(t, setup{})

	c, refused := f.dialChallenge("", "!!!")

	require.Nil(t, c)
	assert.Equal(t, http.StatusUnauthorized, refused.StatusCode)
}

func TestClosesWhenTheServiceCannotProveItself(t *testing.T) {
	machines := mocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(studio, nil)
	machines.EXPECT().Prove(mock.Anything, mock.Anything).Return(nil, errors.New("exposed"))
	f := serve(t, setup{machines: machines})

	c, refused := f.dialChallenge("usr_a", base64.RawURLEncoding.EncodeToString(make([]byte, stream.ChallengeSize)))
	require.Nil(t, refused)

	requireClose(t, c.closed(), websocket.StatusInternalError, "INTERNAL")
}

// helloVectors are the parts of testdata/remote-vectors.json about the proof of a Hello.
type helloVectors struct {
	MachineID string `json:"machine_id"`
	Hello     struct {
		Challenge string `json:"challenge"`
	} `json:"hello"`
	Server struct {
		SigningPrivateKey string `json:"signing_private_key_pkcs8"`
		SigningPublicKey  string `json:"signing_public_key"`
		SealingPrivateKey string `json:"sealing_private_key_pkcs8"`
	} `json:"server"`
}

func decodeStd(t *testing.T, s string) []byte {
	t.Helper()
	b, err := base64.StdEncoding.DecodeString(s)
	require.NoError(t, err)
	return b
}

// The service of the vectors, its keys and its machine, answers the challenge of the vectors with a
// proof the app verifies as it does the one of the vectors.
func TestTheProofOfTheHelloOfTheVectorsVerifies(t *testing.T) {
	raw, err := os.ReadFile("../../testdata/remote-vectors.json")
	require.NoError(t, err)
	var v helloVectors
	require.NoError(t, json.Unmarshal(raw, &v))
	cfg := config.Config{DataDir: t.TempDir()}
	require.NoError(t, os.WriteFile(filepath.Join(cfg.DataDir, "machine-id"), []byte(v.MachineID+"\n"), 0o600))
	for path, key := range map[string]string{
		cfg.SigningKeyPath(): v.Server.SigningPrivateKey, cfg.SealingKeyPath(): v.Server.SealingPrivateKey,
	} {
		require.NoError(t, os.WriteFile(path, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: decodeStd(t, key)}), 0o600))
	}
	keys := serverkeyfile.New(cfg.SigningKeyPath(), cfg.SealingKeyPath())
	f := serve(t, setup{machines: machine.NewMachineServiceWithHostname(cfg, func() (string, error) { return "turing", nil }, keys)})

	c, refused := f.dialChallenge("usr_a", v.Hello.Challenge)
	require.Nil(t, refused)
	hello := c.next().GetHello()

	require.NotNil(t, hello)
	assert.Equal(t, v.MachineID, hello.GetMachine().GetId())
	assert.Equal(t, decodeStd(t, v.Server.SigningPublicKey), hello.GetMachine().GetKeys().GetSigningPublicKey())
	signing, err := p256.ParsePublicKey(hello.GetMachine().GetKeys().GetSigningPublicKey())
	require.NoError(t, err)
	challenge, err := base64.RawURLEncoding.DecodeString(v.Hello.Challenge)
	require.NoError(t, err)
	digest := sha256.Sum256([]byte("hubloo-hello-v1" + string(challenge) + hello.GetMachine().GetId()))
	assert.True(t, p256.Verify(signing, digest[:], hello.GetServerProof()))
}
