package memory_test

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/config"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/pairing"
	"github.com/hubloo/hubloo/internal/pairing/memory"
	"github.com/hubloo/hubloo/internal/pairing/pairingtest"
	"github.com/hubloo/hubloo/internal/serverkey"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/user"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
)

func open(t *testing.T, env *pairingtest.Env) pairing.Pairing {
	t.Helper()
	return memory.New(memory.Options{PublicURL: env.PublicURL, Mode: env.Mode, Now: env.Clock.Now},
		env.Users, env.Keys, env.Server, env.Machines, zerolog.Nop())
}

func TestContract(t *testing.T) {
	pairingtest.Run(t, open)
}

// vectors is the pairing of testdata/remote-vectors.json.
type vectors struct {
	Pairing struct {
		Address     string `json:"address"`
		Code        string `json:"code"`
		CodeID      string `json:"code_id"`
		Mode        string `json:"mode"`
		PersonKeyID string `json:"person_key_id"`
		Proof       string `json:"proof"`
		Secret      string `json:"secret"`
		ServerKeyID string `json:"server_key_id"`
	} `json:"pairing"`
	Person struct {
		PublicKey string `json:"public_key"`
	} `json:"person"`
}

func readVectors(t *testing.T) vectors {
	t.Helper()
	raw, err := os.ReadFile("../../../testdata/remote-vectors.json")
	require.NoError(t, err)
	var v vectors
	require.NoError(t, json.Unmarshal(raw, &v))
	return v
}

func decode(t *testing.T, s string) []byte {
	t.Helper()
	b, err := base64.StdEncoding.DecodeString(s)
	require.NoError(t, err)
	return b
}

func TestTheCodeAndTheProofOfTheVectorsHold(t *testing.T) {
	v := readVectors(t).Pairing
	person := readVectors(t).Person
	env := pairingtest.NewEnv(t)
	require.Equal(t, pairingtest.ServerKeyID, v.ServerKeyID)
	require.Equal(t, "NETWORK_MODE_MTLS", v.Mode)
	p := memory.New(memory.Options{
		PublicURL: v.Address, Mode: hubloov1.NetworkMode_NETWORK_MODE_MTLS, Now: env.Clock.Now,
		Random: bytes.NewReader(decode(t, v.Secret)),
		NewID:  func() (string, error) { return v.CodeID, nil },
	}, env.Users, env.Keys, env.Server, env.Machines, zerolog.Nop())

	created, err := p.Create(t.Context(), &hubloov1.CreatePairingRequest{
		Target: &hubloov1.CreatePairingRequest_NewUserName{NewUserName: "antoine"},
	})
	require.NoError(t, err)

	assert.Equal(t, v.Code, created.GetCode(), "the code of the vectors, byte for byte")
	assert.Equal(t, decode(t, v.Proof), pairing.Proof(decode(t, v.Secret), v.CodeID, v.ServerKeyID, v.PersonKeyID))
	paired, err := p.Pair(t.Context(), &hubloov1.PairRequest{
		CodeId: v.CodeID, PublicKey: decode(t, person.PublicKey), Proof: decode(t, v.Proof),
	}, transport.Peer{Certified: true, Key: decode(t, person.PublicKey)})
	require.NoError(t, err)
	assert.Equal(t, "antoine", paired.GetUser().GetName())
	key, err := env.Keys.Find(t.Context(), v.PersonKeyID)
	require.NoError(t, err)
	assert.Equal(t, paired.GetUser().GetId(), key.UserID)
}

func TestModuleProvidesThePairingOfTheConfiguration(t *testing.T) {
	env := pairingtest.NewEnv(t)
	var p pairing.Pairing
	fxtest.New(t,
		fx.Supply(config.Config{Network: config.NetworkCloudflare, PublicURL: "https://hubloo.example.com"}, zerolog.Nop()),
		fx.Supply(fx.Annotate(env.Users, fx.As(new(user.UserRepository)))),
		fx.Supply(fx.Annotate(env.Keys, fx.As(new(user.KeyRepository)))),
		fx.Supply(fx.Annotate(env.Server, fx.As(new(serverkey.ServerKey)))),
		fx.Supply(fx.Annotate(env.Machines, fx.As(new(machine.MachineService)))),
		memory.Module, fx.Populate(&p)).RequireStart().RequireStop()

	created, err := p.Create(t.Context(), &hubloov1.CreatePairingRequest{
		Target: &hubloov1.CreatePairingRequest_NewUserName{NewUserName: "antoine"},
	})
	require.NoError(t, err)
	code, err := pairing.DecodeCode(created.GetCode())
	require.NoError(t, err)

	assert.Equal(t, "https://hubloo.example.com", code.GetAddress())
	assert.Equal(t, hubloov1.NetworkMode_NETWORK_MODE_CLOUDFLARE, code.GetMode())
	assert.WithinDuration(t, time.Now().Add(pairing.Lifetime), created.GetPairing().GetExpireTime().AsTime(), time.Minute)
}

func TestModeFollowsTheNetwork(t *testing.T) {
	assert.Equal(t, hubloov1.NetworkMode_NETWORK_MODE_MTLS, memory.Mode(config.NetworkMTLS))
	assert.Equal(t, hubloov1.NetworkMode_NETWORK_MODE_CLOUDFLARE, memory.Mode(config.NetworkCloudflare))
	assert.Equal(t, hubloov1.NetworkMode_NETWORK_MODE_UNSPECIFIED, memory.Mode(config.NetworkOff))
	assert.Equal(t, hubloov1.NetworkMode_NETWORK_MODE_UNSPECIFIED, memory.Mode(""))
}

func newUser(name string) *hubloov1.CreatePairingRequest {
	return &hubloov1.CreatePairingRequest{Target: &hubloov1.CreatePairingRequest_NewUserName{NewUserName: name}}
}

// pairRequest is the request of person for the code created.
func pairRequest(t *testing.T, created *hubloov1.CreatePairingResponse, person pairingtest.Person) *hubloov1.PairRequest {
	t.Helper()
	code, err := pairing.DecodeCode(created.GetCode())
	require.NoError(t, err)
	return &hubloov1.PairRequest{
		CodeId: code.GetCodeId(), PublicKey: person.PublicKey,
		Proof: pairing.Proof(code.GetSecret(), code.GetCodeId(), code.GetServerKeyId(), person.KeyID),
	}
}

func TestForgetsTheCodesLongExpired(t *testing.T) {
	env := pairingtest.NewEnv(t)
	p := open(t, env)
	old, err := p.Create(t.Context(), newUser("antoine"))
	require.NoError(t, err)
	env.Clock.Advance(pairing.Lifetime + time.Minute)
	_, err = p.Get(t.Context(), old.GetPairing().GetCodeId())
	require.NoError(t, err, "an expired code stays readable a while")

	env.Clock.Advance(time.Hour)
	_, err = p.Create(t.Context(), newUser("leo"))
	require.NoError(t, err)

	_, err = p.Get(t.Context(), old.GetPairing().GetCodeId())
	require.ErrorIs(t, err, pairing.ErrNotFound)
}

func TestCreateFailsWhenItsPiecesFail(t *testing.T) {
	disk := errors.New("disk")

	env := pairingtest.NewEnv(t)
	env.Server.Err = disk
	_, err := open(t, env).Create(t.Context(), newUser("antoine"))
	require.ErrorIs(t, err, disk)

	env = pairingtest.NewEnv(t)
	p := memory.New(memory.Options{PublicURL: env.PublicURL, Mode: env.Mode, NewID: func() (string, error) { return "", disk }},
		env.Users, env.Keys, env.Server, env.Machines, zerolog.Nop())
	_, err = p.Create(t.Context(), newUser("antoine"))
	require.ErrorIs(t, err, disk)

	p = memory.New(memory.Options{PublicURL: env.PublicURL, Mode: env.Mode, Random: bytes.NewReader(nil)},
		env.Users, env.Keys, env.Server, env.Machines, zerolog.Nop())
	_, err = p.Create(t.Context(), newUser("antoine"))
	require.ErrorContains(t, err, "make the secret of a code")

	users := usermocks.NewUserRepository(t)
	users.EXPECT().EnsureDefault(mock.Anything).Return(nil, disk).Once()
	p = memory.New(memory.Options{PublicURL: env.PublicURL, Mode: env.Mode}, users, env.Keys, env.Server, env.Machines, zerolog.Nop())
	_, err = p.Create(t.Context(), newUser("antoine"))
	require.ErrorIs(t, err, disk)

	users.EXPECT().EnsureDefault(mock.Anything).Return(&user.User{ID: "usr_01"}, nil)
	users.EXPECT().FindByName(mock.Anything, "antoine").Return(nil, disk)
	_, err = p.Create(t.Context(), newUser("antoine"))
	require.ErrorIs(t, err, disk)
}

func TestPairConsumesTheCodeEvenWhenItsPiecesFail(t *testing.T) {
	disk := errors.New("disk")
	person := pairingtest.NewPerson(t)
	for name, fail := range map[string]func(env *pairingtest.Env){
		"machine": func(env *pairingtest.Env) { env.Machines.Err = disk },
		"keys":    func(env *pairingtest.Env) { env.Keys.Err = disk },
	} {
		env := pairingtest.NewEnv(t)
		p := open(t, env)
		created, err := p.Create(t.Context(), newUser("antoine"))
		require.NoError(t, err)
		fail(env)

		_, err = p.Pair(t.Context(), pairRequest(t, created, person), transport.Peer{})

		require.ErrorIs(t, err, disk, name)
		assert.False(t, p.Pending(), name)
	}
}

func TestAPersonLeftWithoutAKeyIsRemoved(t *testing.T) {
	disk := errors.New("disk")
	env := pairingtest.NewEnv(t)
	keys := usermocks.NewKeyRepository(t)
	keys.EXPECT().Find(mock.Anything, mock.Anything).Return(nil, user.ErrKeyNotFound)
	keys.EXPECT().Add(mock.Anything, mock.Anything, mock.Anything).Return(nil, disk)
	p := memory.New(memory.Options{PublicURL: env.PublicURL, Mode: env.Mode}, env.Users, keys, env.Server, env.Machines, zerolog.Nop())
	created, err := p.Create(t.Context(), newUser("antoine"))
	require.NoError(t, err)

	_, err = p.Pair(t.Context(), pairRequest(t, created, pairingtest.NewPerson(t)), transport.Peer{})

	require.ErrorIs(t, err, disk)
	_, err = env.Users.FindByName(t.Context(), "antoine")
	require.ErrorIs(t, err, user.ErrNotFound, "removed")
}

func TestPairLogsWhatHappenedButNeverTheSecrets(t *testing.T) {
	env := pairingtest.NewEnv(t)
	var logs bytes.Buffer
	p := memory.New(memory.Options{PublicURL: env.PublicURL, Mode: env.Mode, Now: env.Clock.Now},
		env.Users, env.Keys, env.Server, env.Machines, zerolog.New(&logs))
	person := pairingtest.NewPerson(t)
	created, err := p.Create(t.Context(), newUser("antoine"))
	require.NoError(t, err)
	code, err := pairing.DecodeCode(created.GetCode())
	require.NoError(t, err)
	wrong := pairRequest(t, created, person)
	wrong.Proof[0] ^= 1
	_, err = p.Pair(t.Context(), wrong, transport.Peer{Address: "203.0.113.7"})
	require.ErrorIs(t, err, pairing.ErrRefused)
	req := pairRequest(t, created, person)
	req.DeviceName = "Mac\nof Antoine " + string(bytes.Repeat([]byte("x"), 100))

	_, err = p.Pair(t.Context(), req, transport.Peer{Address: "203.0.113.7"})
	require.NoError(t, err)

	_, err = p.Pair(t.Context(), &hubloov1.PairRequest{
		CodeId: strings.Repeat("x", 4096), PublicKey: person.PublicKey,
	}, transport.Peer{Address: "203.0.113.7"})
	require.ErrorIs(t, err, pairing.ErrRefused)

	text := logs.String()
	assert.NotContains(t, text, "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
		"the identifier a client sent is never logged")
	assert.Contains(t, text, "no such code pending")
	assert.Contains(t, text, "wrong proof")
	assert.Contains(t, text, "paired a key")
	assert.Contains(t, text, `"device":"Macof Antoine xxx`)
	assert.NotContains(t, text, "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", "the name of a device is cut")
	for _, secret := range []string{
		created.GetCode(), base64.StdEncoding.EncodeToString(code.GetSecret()),
		base64.RawURLEncoding.EncodeToString(code.GetSecret()), base64.StdEncoding.EncodeToString(req.GetProof()),
	} {
		assert.NotContains(t, text, secret)
	}
}

func TestPairWithoutANameFailsWhenItsPiecesFail(t *testing.T) {
	disk := errors.New("disk")
	env := pairingtest.NewEnv(t)
	person := pairingtest.NewPerson(t)
	users := usermocks.NewUserRepository(t)
	users.EXPECT().EnsureDefault(mock.Anything).Return(&user.User{ID: "usr_01"}, nil)
	users.EXPECT().List(mock.Anything).Return(nil, disk).Once()
	users.EXPECT().Get(mock.Anything, "usr_02").Return(nil, disk).Once()
	p := memory.New(memory.Options{PublicURL: env.PublicURL, Mode: env.Mode}, users, env.Keys, env.Server, env.Machines, zerolog.Nop())
	created, err := p.Create(t.Context(), &hubloov1.CreatePairingRequest{})
	require.NoError(t, err)

	_, err = p.Pair(t.Context(), pairRequest(t, created, person), transport.Peer{})
	require.ErrorIs(t, err, disk, "the people to name the person apart from")
	assert.False(t, p.Pending())

	_, err = env.Keys.Add(t.Context(), "usr_02", person.PublicKey)
	require.NoError(t, err)
	created, err = p.Create(t.Context(), &hubloov1.CreatePairingRequest{})
	require.NoError(t, err)
	_, err = p.Pair(t.Context(), pairRequest(t, created, person), transport.Peer{})
	require.ErrorIs(t, err, disk, "the person who holds the key")
}
