// Package file keeps the key of the service in a file only its owner can read.
package file

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sync"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/keystore"
)

// Module provides the key file of the data directory as the KeyStore.
var Module = fx.Module("keystore", fx.Provide(
	func(cfg config.Config) keystore.KeyStore { return New(cfg.KeyPath()) },
))

type file struct {
	path string
	mu   sync.Mutex
	key  []byte
}

// New returns the KeyStore whose key lives in the file at path.
func New(path string) keystore.KeyStore {
	return &file{path: path}
}

// Key reads the key once, creating it when the file does not exist yet, and keeps it in memory.
func (f *file) Key(context.Context) ([]byte, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.key == nil {
		key, err := f.load()
		if err != nil {
			return nil, err
		}
		f.key = key
	}
	return append([]byte(nil), f.key...), nil
}

func (f *file) load() ([]byte, error) {
	key, err := f.read()
	if !errors.Is(err, fs.ErrNotExist) {
		return key, err
	}
	if err := f.create(); err != nil {
		return nil, err
	}
	return f.read()
}

func (f *file) read() ([]byte, error) {
	info, err := os.Stat(f.path)
	if err != nil {
		return nil, fmt.Errorf("inspect the key: %w", err)
	}
	if info.Mode().Perm()&0o077 != 0 {
		return nil, fmt.Errorf("%s: %w", f.path, keystore.ErrKeyExposed)
	}
	key, err := os.ReadFile(f.path)
	if err != nil {
		return nil, fmt.Errorf("read the key: %w", err)
	}
	if len(key) != keystore.KeySize {
		return nil, fmt.Errorf("%s: %w", f.path, keystore.ErrInvalidKey)
	}
	return key, nil
}

// create writes a new key to a temporary file, then links it into place: the link fails when
// another process created the key meanwhile, so a key is never overwritten nor seen half written.
func (f *file) create() error {
	key := make([]byte, keystore.KeySize)
	_, _ = rand.Read(key)
	dir := filepath.Dir(f.path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create the directory of the key: %w", err)
	}
	tmp, err := os.CreateTemp(dir, ".key-*")
	if err != nil {
		return fmt.Errorf("create the key: %w", err)
	}
	defer func() { _ = os.Remove(tmp.Name()) }()
	_, err = tmp.Write(key)
	if err == nil {
		err = tmp.Sync()
	}
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return fmt.Errorf("write the key: %w", err)
	}
	if err := os.Link(tmp.Name(), f.path); err != nil && !errors.Is(err, fs.ErrExist) {
		return fmt.Errorf("store the key: %w", err)
	}
	return nil
}
