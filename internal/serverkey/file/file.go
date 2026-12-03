// Package file keeps the keys of the service in files only its owner can read: each key a P-256
// private key in PKCS #8, written in PEM.
package file

import (
	"bytes"
	"context"
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/hpke"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sync"

	"go.uber.org/fx"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/datadir"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/serverkey"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// Module provides the key files of the data directory as the ServerKey, and as the Opener of
// those who only open sealed secrets, once the service holds the directory, and reads or makes the
// keys as the service starts: a key that cannot be read stops the start rather than every request
// that needs it.
var Module = fx.Module("serverkey",
	fx.Provide(func(cfg config.Config, _ datadir.Lock) serverkey.ServerKey {
		return New(cfg.SigningKeyPath(), cfg.SealingKeyPath())
	}),
	fx.Provide(func(key serverkey.ServerKey) serverkey.Opener { return key }),
	fx.Invoke(func(lc fx.Lifecycle, key serverkey.ServerKey) {
		lc.Append(fx.StartHook(func(ctx context.Context) error {
			_, err := key.Keys(ctx)
			return err //nolint:wrapcheck // already says what failed
		}))
	}),
)

// pemType is the type of the PEM block of a PKCS #8 private key.
const pemType = "PRIVATE KEY"

type file struct {
	signingPath string
	sealingPath string

	// mu guards keys, read or made by the first call that succeeds and kept for the life of the
	// process: concurrent first calls agree on one set of keys.
	mu   sync.Mutex
	keys *keys
}

// keys are the keys of the service, and what is derived from them once.
type keys struct {
	signing *ecdsa.PrivateKey
	sealing hpke.PrivateKey
	public  *hubloov1.ServerKeys
	keyID   string
}

// New returns the ServerKey whose signing key lives in the file at signingPath and whose sealing
// key lives in the file at sealingPath, each made when it does not exist yet.
func New(signingPath, sealingPath string) serverkey.ServerKey {
	return &file{signingPath: signingPath, sealingPath: sealingPath}
}

func (f *file) Keys(context.Context) (*hubloov1.ServerKeys, error) {
	k, err := f.load()
	if err != nil {
		return nil, err
	}
	return proto.CloneOf(k.public), nil
}

func (f *file) KeyID(context.Context) (string, error) {
	k, err := f.load()
	if err != nil {
		return "", err
	}
	return k.keyID, nil
}

func (f *file) Sign(_ context.Context, digest []byte) ([]byte, error) {
	if len(digest) != sha256.Size {
		return nil, fmt.Errorf("a digest of %d bytes: %w", len(digest), serverkey.ErrInvalidDigest)
	}
	k, err := f.load()
	if err != nil {
		return nil, err
	}
	return p256.Sign(k.signing, digest) //nolint:wrapcheck // already says what failed
}

func (f *file) Signer(context.Context) (crypto.Signer, error) {
	k, err := f.load()
	if err != nil {
		return nil, err
	}
	return k.signing, nil
}

func (f *file) Open(_ context.Context, sealed []byte, info string) ([]byte, error) {
	k, err := f.load()
	if err != nil {
		return nil, err
	}
	plaintext, err := hpke.Open(k.sealing, hpke.HKDFSHA256(), hpke.AES256GCM(), []byte(info), sealed)
	if err != nil {
		return nil, fmt.Errorf("%w: %w", serverkey.ErrUnsealable, err)
	}
	return plaintext, nil
}

// load returns the keys, read or made once.
func (f *file) load() (*keys, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.keys != nil {
		return f.keys, nil
	}
	signing, err := loadKey(f.signingPath)
	if err != nil {
		return nil, fmt.Errorf("load the signing key: %w", err)
	}
	sealing, err := loadKey(f.sealingPath)
	if err != nil {
		return nil, fmt.Errorf("load the sealing key: %w", err)
	}
	k, err := derive(signing, sealing)
	if err != nil {
		return nil, err
	}
	f.keys = k
	return k, nil
}

// derive returns the keys of signing and sealing: the public keys as Machine.keys carries them,
// the key id and the key HPKE opens with.
func derive(signing, sealing *ecdsa.PrivateKey) (*keys, error) {
	signingPublic, err := p256.MarshalPublicKey(&signing.PublicKey)
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	sealingPublic, err := p256.MarshalPublicKey(&sealing.PublicKey)
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	signature, err := p256.Sign(signing, serverkey.SealingKeyDigest(sealingPublic))
	if err != nil {
		return nil, fmt.Errorf("sign the sealing key: %w", err)
	}
	keyID, err := p256.KeyID(signingPublic)
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	exchange, err := sealing.ECDH()
	if err != nil {
		return nil, fmt.Errorf("convert the sealing key: %w", err)
	}
	opener, err := hpke.NewDHKEMPrivateKey(exchange)
	if err != nil {
		return nil, fmt.Errorf("take the sealing key: %w", err)
	}
	return &keys{
		signing: signing, sealing: opener, keyID: keyID,
		public: &hubloov1.ServerKeys{
			SigningPublicKey: signingPublic, SealingPublicKey: sealingPublic, SealingKeySignature: signature,
		},
	}, nil
}

// loadKey reads the key at path, making it when the file does not exist yet.
func loadKey(path string) (*ecdsa.PrivateKey, error) {
	key, err := read(path)
	if !errors.Is(err, fs.ErrNotExist) {
		return key, err
	}
	if err := create(path); err != nil {
		return nil, err
	}
	return read(path)
}

func read(path string) (*ecdsa.PrivateKey, error) {
	info, err := os.Stat(path)
	if err != nil {
		return nil, fmt.Errorf("inspect the key: %w", err)
	}
	if info.Mode().Perm()&0o077 != 0 {
		return nil, fmt.Errorf("%s: %w", path, serverkey.ErrKeyExposed)
	}
	data, err := os.ReadFile(path) //nolint:gosec // the path comes from the configuration
	if err != nil {
		return nil, fmt.Errorf("read the key: %w", err)
	}
	block, rest := pem.Decode(data)
	if block == nil || block.Type != pemType || len(bytes.TrimSpace(rest)) != 0 {
		return nil, fmt.Errorf("%s holds no PEM private key: %w", path, serverkey.ErrInvalidKey)
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("%s holds no PKCS #8 private key: %w", path, serverkey.ErrInvalidKey)
	}
	key, ok := parsed.(*ecdsa.PrivateKey)
	if !ok || key.Curve != elliptic.P256() {
		return nil, fmt.Errorf("%s holds no P-256 key: %w", path, serverkey.ErrInvalidKey)
	}
	return key, nil
}

// create writes a new key to a temporary file, then links it into place: the link fails when
// another process created the key meanwhile, so a key is never overwritten nor seen half written.
func create(path string) error {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return fmt.Errorf("make the key: %w", err)
	}
	der, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return fmt.Errorf("encode the key: %w", err)
	}
	data := pem.EncodeToMemory(&pem.Block{Type: pemType, Bytes: der})
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create the directory of the key: %w", err)
	}
	// The directory may be new: its own entry reaches the disk with its parent.
	if err := syncDir(filepath.Dir(dir)); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, "."+filepath.Base(path)+"-*")
	if err != nil {
		return fmt.Errorf("create the key: %w", err)
	}
	defer func() { _ = os.Remove(tmp.Name()) }()
	_, err = tmp.Write(data)
	if err == nil {
		err = tmp.Sync()
	}
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return fmt.Errorf("write the key: %w", err)
	}
	if err := os.Link(tmp.Name(), path); err != nil {
		// Another process linked its key first, maybe not synced yet: the key read next must
		// survive a power loss as much as one created here.
		if errors.Is(err, fs.ErrExist) {
			return syncDir(dir)
		}
		return fmt.Errorf("store the key: %w", err)
	}
	return syncDir(dir)
}

// syncDir flushes the entries of a directory: without it, a power loss right after the link could
// lose a key the apps already pinned.
func syncDir(dir string) error {
	d, err := os.Open(filepath.Clean(dir))
	if err != nil {
		return fmt.Errorf("open the directory of the key: %w", err)
	}
	defer func() { _ = d.Close() }()
	if err := d.Sync(); err != nil {
		return fmt.Errorf("sync the directory of the key: %w", err)
	}
	return nil
}
