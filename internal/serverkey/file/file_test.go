package file_test

import (
	"crypto/ecdh"
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"sync"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/datadir"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/serverkey"
	"github.com/hubloo/hubloo/internal/serverkey/file"
	"github.com/hubloo/hubloo/internal/serverkey/serverkeytest"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// paths returns the paths of the two keys in dir.
func paths(dir string) (string, string) {
	return filepath.Join(dir, "signing-key.pem"), filepath.Join(dir, "sealing-key.pem")
}

func open(dir string) serverkey.ServerKey {
	return file.New(paths(dir))
}

func TestContract(t *testing.T) {
	serverkeytest.Run(t, func(t *testing.T) serverkey.ServerKey { return open(t.TempDir()) })
}

func TestKeysCreatesFilesOnlyTheirOwnerReads(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	signingPath, sealingPath := paths(dir)

	keys, err := open(dir).Keys(t.Context())
	require.NoError(t, err)

	for path, public := range map[string][]byte{signingPath: keys.GetSigningPublicKey(), sealingPath: keys.GetSealingPublicKey()} {
		info, err := os.Stat(path)
		require.NoError(t, err)
		assert.Equal(t, fs.FileMode(0o600), info.Mode().Perm(), path)
		key := readPEM(t, path)
		stored, err := p256.MarshalPublicKey(&key.PublicKey)
		require.NoError(t, err)
		assert.Equal(t, public, stored, path)
	}
	info, err := os.Stat(dir)
	require.NoError(t, err)
	assert.Equal(t, fs.FileMode(0o700), info.Mode().Perm())
	leftovers, err := filepath.Glob(filepath.Join(dir, ".*"))
	require.NoError(t, err)
	assert.Empty(t, leftovers)
}

// readPEM reads the PKCS #8 key of P-256 in the PEM file at path.
func readPEM(t *testing.T, path string) *ecdsa.PrivateKey {
	t.Helper()
	data, err := os.ReadFile(path)
	require.NoError(t, err)
	block, rest := pem.Decode(data)
	require.NotNil(t, block)
	assert.Empty(t, rest)
	assert.Equal(t, "PRIVATE KEY", block.Type)
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	require.NoError(t, err)
	key, ok := parsed.(*ecdsa.PrivateKey)
	require.True(t, ok)
	assert.Equal(t, elliptic.P256(), key.Curve)
	return key
}

func TestKeysReadsTheExistingKeys(t *testing.T) {
	dir := t.TempDir()
	first, err := open(dir).Keys(t.Context())
	require.NoError(t, err)

	second, err := open(dir).Keys(t.Context())

	require.NoError(t, err)
	assert.Equal(t, first.GetSigningPublicKey(), second.GetSigningPublicKey())
	assert.Equal(t, first.GetSealingPublicKey(), second.GetSealingPublicKey())
}

func TestKeysMakesTheKeyThatIsMissing(t *testing.T) {
	dir := t.TempDir()
	signingPath, sealingPath := paths(dir)
	first, err := open(dir).Keys(t.Context())
	require.NoError(t, err)
	require.NoError(t, os.Remove(sealingPath))

	second, err := open(dir).Keys(t.Context())

	require.NoError(t, err)
	assert.Equal(t, first.GetSigningPublicKey(), second.GetSigningPublicKey())
	assert.NotEqual(t, first.GetSealingPublicKey(), second.GetSealingPublicKey())
	assert.FileExists(t, signingPath)
	assert.FileExists(t, sealingPath)
}

func TestStoresRacingToCreateTheKeysAgreeOnThem(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	const stores = 16
	keys := make([]*hubloov1.ServerKeys, stores)
	errs := make([]error, stores)
	var wg sync.WaitGroup
	for i := range stores {
		wg.Go(func() { keys[i], errs[i] = open(dir).Keys(t.Context()) })
	}
	wg.Wait()

	require.NoError(t, errors.Join(errs...))
	for _, got := range keys[1:] {
		assert.Equal(t, keys[0].GetSigningPublicKey(), got.GetSigningPublicKey())
		assert.Equal(t, keys[0].GetSealingPublicKey(), got.GetSealingPublicKey())
	}
	leftovers, err := filepath.Glob(filepath.Join(dir, ".*"))
	require.NoError(t, err)
	assert.Empty(t, leftovers)
}

func TestConcurrentFirstCallsOfAStoreAgreeOnItsKeys(t *testing.T) {
	key := open(t.TempDir())
	const callers = 16
	keys := make([]*hubloov1.ServerKeys, callers)
	errs := make([]error, callers)
	var wg sync.WaitGroup
	for i := range callers {
		wg.Go(func() { keys[i], errs[i] = key.Keys(t.Context()) })
	}
	wg.Wait()

	require.NoError(t, errors.Join(errs...))
	for _, got := range keys[1:] {
		assert.True(t, proto.Equal(keys[0], got))
	}
}

// writeKey writes der, a PKCS #8 key, in PEM at path, readable by its owner alone.
func writeKey(t *testing.T, path string, der []byte) {
	t.Helper()
	require.NoError(t, os.WriteFile(path, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}), 0o600))
}

func TestKeysRefusesAKeyOthersCanRead(t *testing.T) {
	for _, exposed := range []func(dir string) string{
		func(dir string) string { signing, _ := paths(dir); return signing },
		func(dir string) string { _, sealing := paths(dir); return sealing },
	} {
		dir := t.TempDir()
		_, err := open(dir).Keys(t.Context())
		require.NoError(t, err)
		require.NoError(t, os.Chmod(exposed(dir), 0o640))

		_, err = open(dir).Keys(t.Context())

		require.ErrorIs(t, err, serverkey.ErrKeyExposed)
	}
}

func TestKeysRefusesWhatIsNoKeyOfP256(t *testing.T) {
	p384, err := ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	require.NoError(t, err)
	p384DER, err := x509.MarshalPKCS8PrivateKey(p384)
	require.NoError(t, err)
	_, edKey, err := ed25519.GenerateKey(rand.Reader)
	require.NoError(t, err)
	edDER, err := x509.MarshalPKCS8PrivateKey(edKey)
	require.NoError(t, err)
	x25519, err := ecdh.X25519().GenerateKey(rand.Reader)
	require.NoError(t, err)
	xDER, err := x509.MarshalPKCS8PrivateKey(x25519)
	require.NoError(t, err)
	p256Key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	p256DER, err := x509.MarshalPKCS8PrivateKey(p256Key)
	require.NoError(t, err)
	valid := pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: p256DER})

	for name, data := range map[string][]byte{
		"not PEM":          []byte("not a key"),
		"another block":    pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: p256DER}),
		"not PKCS #8":      pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: []byte("junk")}),
		"P-384":            pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: p384DER}),
		"Ed25519":          pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: edDER}),
		"X25519":           pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: xDER}),
		"two keys in one":  append(append([]byte(nil), valid...), valid...),
		"empty":            nil,
		"trailing garbage": append(append([]byte(nil), valid...), "junk"...),
	} {
		dir := t.TempDir()
		signing, _ := paths(dir)
		require.NoError(t, os.WriteFile(signing, data, 0o600))

		_, err := open(dir).Keys(t.Context())

		require.ErrorIs(t, err, serverkey.ErrInvalidKey, name)
	}
}

func TestKeysTakesAValidKeyWithATrailingNewline(t *testing.T) {
	dir := t.TempDir()
	signing, _ := paths(dir)
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	der, err := x509.MarshalPKCS8PrivateKey(key)
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(signing, append(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}), '\n'), 0o600))

	keys, err := open(dir).Keys(t.Context())

	require.NoError(t, err)
	want, err := p256.MarshalPublicKey(&key.PublicKey)
	require.NoError(t, err)
	assert.Equal(t, want, keys.GetSigningPublicKey())
}

func TestEveryCallFailsWhenTheKeysCannotBeLoaded(t *testing.T) {
	dir := t.TempDir()
	signing, _ := paths(dir)
	require.NoError(t, os.WriteFile(signing, []byte("not a key"), 0o600))
	key := open(dir)
	digest := sha256.Sum256(nil)

	_, err := key.Keys(t.Context())
	require.ErrorIs(t, err, serverkey.ErrInvalidKey)
	_, err = key.KeyID(t.Context())
	require.ErrorIs(t, err, serverkey.ErrInvalidKey)
	_, err = key.Sign(t.Context(), digest[:])
	require.ErrorIs(t, err, serverkey.ErrInvalidKey)
	_, err = key.Signer(t.Context())
	require.ErrorIs(t, err, serverkey.ErrInvalidKey)
	_, err = key.Open(t.Context(), []byte("sealed"), serverkeytest.Info)
	require.ErrorIs(t, err, serverkey.ErrInvalidKey)
}

func TestKeysFailsWhenAKeyIsUnreadable(t *testing.T) {
	dir := t.TempDir()
	_, sealing := paths(dir)
	_, err := open(dir).Keys(t.Context())
	require.NoError(t, err)
	require.NoError(t, os.Chmod(sealing, 0o200))

	_, err = open(dir).Keys(t.Context())

	require.ErrorContains(t, err, "read the key")
}

func TestKeysFailsWhenAKeyIsAFolder(t *testing.T) {
	dir := t.TempDir()
	signing, _ := paths(dir)
	require.NoError(t, os.Mkdir(signing, 0o700))

	_, err := open(dir).Keys(t.Context())

	require.Error(t, err)
}

func TestKeysFailsWhenTheDirectoryCannotBeCreated(t *testing.T) {
	parent := filepath.Join(t.TempDir(), "file")
	require.NoError(t, os.WriteFile(parent, nil, 0o600))

	_, err := open(filepath.Join(parent, "data")).Keys(t.Context())

	require.Error(t, err)
}

func TestKeysFailsWhenTheDirectoryIsReadOnly(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	require.NoError(t, os.Mkdir(dir, 0o500))
	t.Cleanup(func() { _ = os.Chmod(dir, 0o700) })

	_, err := open(dir).Keys(t.Context())

	require.ErrorContains(t, err, "create the key")
}

// vectors are the parts of testdata/remote-vectors.json about the keys of the service.
type vectors struct {
	MachineID string `json:"machine_id"`
	Server    struct {
		SigningPrivateKey   string `json:"signing_private_key_pkcs8"`
		SigningPublicKey    string `json:"signing_public_key"`
		SigningKeyID        string `json:"signing_key_id"`
		SealingPrivateKey   string `json:"sealing_private_key_pkcs8"`
		SealingPublicKey    string `json:"sealing_public_key"`
		SealingKeySignature string `json:"sealing_key_signature"`
	} `json:"server"`
	SealedSecrets struct {
		Info               string            `json:"info"`
		Plaintext          string            `json:"plaintext"`
		Sealed             string            `json:"sealed"`
		Env                map[string]string `json:"env"`
		Credentials        map[string]string `json:"credentials"`
		ClaudeSettingsJSON string            `json:"claude_settings_json"`
	} `json:"sealed_secrets"`
}

func decode(t *testing.T, s string) []byte {
	t.Helper()
	b, err := base64.StdEncoding.DecodeString(s)
	require.NoError(t, err)
	return b
}

// The keys of the vectors, stored as the service stores its own, give what the app expects of
// them: the public keys, the key id, and the secrets the app sealed.
func TestTheKeysOfTheVectorsOpenTheSecretsTheAppSealed(t *testing.T) {
	raw, err := os.ReadFile("../../../testdata/remote-vectors.json")
	require.NoError(t, err)
	var v vectors
	require.NoError(t, json.Unmarshal(raw, &v))
	dir := t.TempDir()
	signingPath, sealingPath := paths(dir)
	writeKey(t, signingPath, decode(t, v.Server.SigningPrivateKey))
	writeKey(t, sealingPath, decode(t, v.Server.SealingPrivateKey))
	key := open(dir)

	keys, err := key.Keys(t.Context())
	require.NoError(t, err)
	assert.Equal(t, decode(t, v.Server.SigningPublicKey), keys.GetSigningPublicKey())
	assert.Equal(t, decode(t, v.Server.SealingPublicKey), keys.GetSealingPublicKey())
	signing, err := p256.ParsePublicKey(keys.GetSigningPublicKey())
	require.NoError(t, err)
	digest := serverkey.SealingKeyDigest(keys.GetSealingPublicKey())
	assert.True(t, p256.Verify(signing, digest, keys.GetSealingKeySignature()))
	assert.True(t, p256.Verify(signing, digest, decode(t, v.Server.SealingKeySignature)), "the signature of the vectors signs the same")
	keyID, err := key.KeyID(t.Context())
	require.NoError(t, err)
	assert.Equal(t, v.Server.SigningKeyID, keyID)

	opened, err := key.Open(t.Context(), decode(t, v.SealedSecrets.Sealed), v.SealedSecrets.Info)
	require.NoError(t, err)
	assert.Equal(t, decode(t, v.SealedSecrets.Plaintext), opened)
	secrets := &hubloov1.SessionSecrets{}
	require.NoError(t, proto.Unmarshal(opened, secrets))
	assert.Equal(t, v.SealedSecrets.Env, secrets.GetEnv())
	assert.Equal(t, v.SealedSecrets.Credentials, secrets.GetCredentials())
	assert.Equal(t, v.SealedSecrets.ClaudeSettingsJSON, secrets.GetClaudeSettingsJson())
	assert.Equal(t, serverkeytest.Info, v.SealedSecrets.Info)
}

func TestModuleMakesTheKeysOfTheDataDirectoryAsTheServiceStarts(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	var (
		key    serverkey.ServerKey
		opener serverkey.Opener
	)
	app := fxtest.New(t, fx.Supply(cfg, datadir.Lock{Dir: cfg.DataDir}), file.Module, fx.Populate(&key, &opener))

	app.RequireStart()
	assert.FileExists(t, cfg.SigningKeyPath())
	assert.FileExists(t, cfg.SealingKeyPath())
	app.RequireStop()

	assert.Same(t, key, opener, "the opener is the key of the service")
	keys, err := key.Keys(t.Context())
	require.NoError(t, err)
	stored := readPEM(t, cfg.SigningKeyPath())
	want, err := p256.MarshalPublicKey(&stored.PublicKey)
	require.NoError(t, err)
	assert.Equal(t, want, keys.GetSigningPublicKey())
}

func TestModuleFailsTheStartWhenAKeyIsExposed(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	_, err := file.New(cfg.SigningKeyPath(), cfg.SealingKeyPath()).Keys(t.Context())
	require.NoError(t, err)
	require.NoError(t, os.Chmod(cfg.SigningKeyPath(), 0o644))
	app := fx.New(fx.Supply(cfg, datadir.Lock{Dir: cfg.DataDir}), file.Module, fx.NopLogger)

	err = app.Start(t.Context())

	require.ErrorIs(t, err, serverkey.ErrKeyExposed)
}
