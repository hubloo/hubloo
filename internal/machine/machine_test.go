package machine_test

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/config"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/machine"
	serverkeyfile "github.com/hubloo/hubloo/internal/serverkey/file"
	serverkeymocks "github.com/hubloo/hubloo/internal/serverkey/mocks"
	"github.com/hubloo/hubloo/pkg/kit/id"
	"github.com/hubloo/hubloo/pkg/kit/p256"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

func named(name string) machine.Hostname { return func() (string, error) { return name, nil } }

// serviceKeys are the public keys keys gives.
var serviceKeys = &hubloov1.ServerKeys{
	SigningPublicKey: []byte("signing"), SealingPublicKey: []byte("sealing"), SealingKeySignature: []byte("signature"),
}

// keys returns keys of a service that gives serviceKeys.
func keys(t *testing.T) *serverkeymocks.ServerKey {
	t.Helper()
	k := serverkeymocks.NewServerKey(t)
	k.EXPECT().Keys(mock.Anything).Return(proto.CloneOf(serviceKeys), nil).Maybe()
	return k
}

func TestGetCreatesAndKeepsTheIdentifier(t *testing.T) {
	cfg := config.Config{DataDir: filepath.Join(t.TempDir(), "data")}
	svc := machine.NewMachineServiceWithHostname(cfg, named("studio.local"), keys(t))

	first, err := svc.Get(t.Context())
	require.NoError(t, err)
	second, err := machine.NewMachineServiceWithHostname(cfg, named("studio.local"), keys(t)).Get(t.Context())
	require.NoError(t, err)

	assert.True(t, id.HasPrefix(first.GetId(), "mch"))
	assert.Equal(t, first.GetId(), second.GetId())
	assert.Equal(t, "studio", first.GetName())
	assert.Equal(t, runtime.GOOS, first.GetOs())
	assert.Equal(t, runtime.GOARCH, first.GetArch())
	assert.Equal(t, []string{"v1"}, first.GetApiVersions())
	assert.True(t, proto.Equal(serviceKeys, first.GetKeys()), "the machine carries the keys of its service")
	info, err := os.Stat(filepath.Join(cfg.DataDir, "machine-id"))
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o600), info.Mode().Perm())
}

func TestConcurrentFirstGetsAgreeOnOneIdentifier(t *testing.T) {
	cfg := config.Config{DataDir: filepath.Join(t.TempDir(), "data")}
	services := []machine.MachineService{
		machine.NewMachineServiceWithHostname(cfg, named("studio"), keys(t)),
		machine.NewMachineServiceWithHostname(cfg, named("studio"), keys(t)),
	}
	const callers = 16
	ids := make(chan string, callers)
	errs := make(chan error, callers)
	var wg sync.WaitGroup
	for i := range callers {
		wg.Go(func() {
			got, err := services[i%len(services)].Get(t.Context())
			errs <- err
			ids <- got.GetId()
		})
	}
	wg.Wait()
	close(ids)
	close(errs)

	for err := range errs {
		require.NoError(t, err)
	}
	seen := map[string]bool{}
	for got := range ids {
		seen[got] = true
	}
	assert.Len(t, seen, 1)
	entries, err := os.ReadDir(cfg.DataDir)
	require.NoError(t, err)
	assert.Len(t, entries, 1, "no temporary file is left behind")
}

func TestGetKeepsTheIdentifierItRead(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	svc := machine.NewMachineServiceWithHostname(cfg, named("x"), keys(t))
	first, err := svc.Get(t.Context())
	require.NoError(t, err)
	require.NoError(t, os.Remove(filepath.Join(cfg.DataDir, "machine-id")))

	second, err := svc.Get(t.Context())

	require.NoError(t, err)
	assert.Equal(t, first.GetId(), second.GetId())
}

func TestGetFailsWhenTheIdentifierCannotBeRead(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	require.NoError(t, os.Mkdir(filepath.Join(cfg.DataDir, "machine-id"), 0o700))

	_, err := machine.NewMachineServiceWithHostname(cfg, named("x"), keys(t)).Get(t.Context())

	require.ErrorContains(t, err, "read the identifier of the machine")
}

func TestGetFailsWhenTheDataDirectoryIsReadOnly(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	require.NoError(t, os.Chmod(cfg.DataDir, 0o500))
	t.Cleanup(func() { _ = os.Chmod(cfg.DataDir, 0o700) })

	_, err := machine.NewMachineServiceWithHostname(cfg, named("x"), keys(t)).Get(t.Context())

	require.ErrorContains(t, err, "write the identifier of the machine")
}

func TestGetRefusesACorruptIdentifier(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	require.NoError(t, os.WriteFile(filepath.Join(cfg.DataDir, "machine-id"), []byte("nope"), 0o600))

	_, err := machine.NewMachineServiceWithHostname(cfg, named("x"), keys(t)).Get(t.Context())

	require.ErrorContains(t, err, "holds no machine identifier")
}

func TestGetFailsWithoutAName(t *testing.T) {
	svc := machine.NewMachineServiceWithHostname(config.Config{DataDir: t.TempDir()},
		func() (string, error) { return "", errors.New("no name") }, keys(t))

	_, err := svc.Get(t.Context())

	require.ErrorContains(t, err, "name of the machine")
}

func TestGetFailsWhenTheDataDirectoryCannotBeCreated(t *testing.T) {
	file := filepath.Join(t.TempDir(), "file")
	require.NoError(t, os.WriteFile(file, nil, 0o600))

	_, err := machine.NewMachineServiceWithHostname(config.Config{DataDir: filepath.Join(file, "data")}, named("x"), keys(t)).Get(t.Context())

	require.Error(t, err)
}

func TestNewMachineServiceReadsTheHostname(t *testing.T) {
	got, err := machine.NewMachineService(config.Config{DataDir: t.TempDir()}, system.New(), keys(t)).Get(t.Context())

	require.NoError(t, err)
	assert.NotEmpty(t, got.GetName())
}

func TestGetFailsWhenTheKeysCannotBeRead(t *testing.T) {
	broken := serverkeymocks.NewServerKey(t)
	broken.EXPECT().Keys(mock.Anything).Return(nil, errors.New("exposed"))

	_, err := machine.NewMachineServiceWithHostname(config.Config{DataDir: t.TempDir()}, named("x"), broken).Get(t.Context())

	require.ErrorContains(t, err, "read the keys of the service")
}

// helloVectors are the parts of testdata/remote-vectors.json about the proof of a Hello.
type helloVectors struct {
	MachineID string `json:"machine_id"`
	Hello     struct {
		Challenge string `json:"challenge"`
		Digest    string `json:"digest"`
	} `json:"hello"`
	Server struct {
		SigningPrivateKey string `json:"signing_private_key_pkcs8"`
		SigningPublicKey  string `json:"signing_public_key"`
		SealingPrivateKey string `json:"sealing_private_key_pkcs8"`
	} `json:"server"`
}

// helloOf reads the vectors and writes their machine identifier in the data directory of cfg.
func helloOf(t *testing.T, cfg config.Config) (helloVectors, []byte) {
	t.Helper()
	raw, err := os.ReadFile("../../testdata/remote-vectors.json")
	require.NoError(t, err)
	var v helloVectors
	require.NoError(t, json.Unmarshal(raw, &v))
	require.NoError(t, os.WriteFile(filepath.Join(cfg.DataDir, "machine-id"), []byte(v.MachineID+"\n"), 0o600))
	challenge, err := base64.RawURLEncoding.DecodeString(v.Hello.Challenge)
	require.NoError(t, err)
	return v, challenge
}

func decode(t *testing.T, s string) []byte {
	t.Helper()
	b, err := base64.StdEncoding.DecodeString(s)
	require.NoError(t, err)
	return b
}

func TestProveSignsTheDigestOfTheChallengeAndTheMachine(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	v, challenge := helloOf(t, cfg)
	signer := serverkeymocks.NewServerKey(t)
	signer.EXPECT().Sign(mock.Anything, decode(t, v.Hello.Digest)).Return([]byte("proof"), nil)

	proof, err := machine.NewMachineServiceWithHostname(cfg, named("x"), signer).Prove(t.Context(), challenge)

	require.NoError(t, err)
	assert.Equal(t, []byte("proof"), proof)
}

// The keys of the vectors, stored as the service stores its own, prove the Hello of the vectors as
// the app checks it.
func TestTheProofOfTheVectorsVerifiesWithTheKeyOfTheService(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	v, challenge := helloOf(t, cfg)
	for path, key := range map[string]string{
		cfg.SigningKeyPath(): v.Server.SigningPrivateKey, cfg.SealingKeyPath(): v.Server.SealingPrivateKey,
	} {
		require.NoError(t, os.WriteFile(path, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: decode(t, key)}), 0o600))
	}
	keys := serverkeyfile.New(cfg.SigningKeyPath(), cfg.SealingKeyPath())

	proof, err := machine.NewMachineServiceWithHostname(cfg, named("x"), keys).Prove(t.Context(), challenge)

	require.NoError(t, err)
	signing, err := p256.ParsePublicKey(decode(t, v.Server.SigningPublicKey))
	require.NoError(t, err)
	digest := sha256.Sum256([]byte("hubloo-hello-v1" + string(challenge) + v.MachineID))
	assert.Equal(t, decode(t, v.Hello.Digest), digest[:])
	assert.True(t, p256.Verify(signing, digest[:], proof))
}

func TestProveFailsWhenTheKeyCannotSign(t *testing.T) {
	signer := serverkeymocks.NewServerKey(t)
	signer.EXPECT().Sign(mock.Anything, mock.Anything).Return(nil, errors.New("exposed"))

	_, err := machine.NewMachineServiceWithHostname(config.Config{DataDir: t.TempDir()}, named("x"), signer).Prove(t.Context(), make([]byte, 32))

	require.ErrorContains(t, err, "sign the proof of the hello")
}

func TestProveRefusesAChallengeOfAnotherSize(t *testing.T) {
	svc := machine.NewMachineServiceWithHostname(config.Config{DataDir: t.TempDir()}, named("x"), keys(t))

	for _, size := range []int{0, 31, 33} {
		_, err := svc.Prove(t.Context(), make([]byte, size))

		require.ErrorIs(t, err, machine.ErrInvalidChallenge)
	}
}

func TestProveFailsWhenTheIdentifierCannotBeRead(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	require.NoError(t, os.Mkdir(filepath.Join(cfg.DataDir, "machine-id"), 0o700))

	_, err := machine.NewMachineServiceWithHostname(cfg, named("x"), keys(t)).Prove(t.Context(), make([]byte, 32))

	require.ErrorContains(t, err, "read the identifier of the machine")
}
