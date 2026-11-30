package file_test

import (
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

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/datadir"
	"github.com/hubloo/hubloo/internal/keystore"
	"github.com/hubloo/hubloo/internal/keystore/file"
	"github.com/hubloo/hubloo/internal/keystore/keystoretest"
)

func TestContract(t *testing.T) {
	keystoretest.Run(t, func(t *testing.T) keystore.KeyStore {
		return file.New(filepath.Join(t.TempDir(), "key"))
	})
}

func TestKeyCreatesAFileOnlyItsOwnerReads(t *testing.T) {
	path := filepath.Join(t.TempDir(), "data", "key")

	key, err := file.New(path).Key(t.Context())
	require.NoError(t, err)

	stored, err := os.ReadFile(path)
	require.NoError(t, err)
	assert.Equal(t, key, stored)
	info, err := os.Stat(path)
	require.NoError(t, err)
	assert.Equal(t, fs.FileMode(0o600), info.Mode().Perm())
	dir, err := os.Stat(filepath.Dir(path))
	require.NoError(t, err)
	assert.Equal(t, fs.FileMode(0o700), dir.Mode().Perm())
	leftovers, err := filepath.Glob(filepath.Join(filepath.Dir(path), ".key-*"))
	require.NoError(t, err)
	assert.Empty(t, leftovers)
}

func TestKeyReadsTheExistingKey(t *testing.T) {
	path := filepath.Join(t.TempDir(), "key")
	first, err := file.New(path).Key(t.Context())
	require.NoError(t, err)

	second, err := file.New(path).Key(t.Context())

	require.NoError(t, err)
	assert.Equal(t, first, second)
}

func TestStoresRacingToCreateTheKeyAgreeOnIt(t *testing.T) {
	path := filepath.Join(t.TempDir(), "data", "key")
	const stores = 16
	keys := make([][]byte, stores)
	errs := make([]error, stores)
	var wg sync.WaitGroup
	for i := range stores {
		wg.Go(func() { keys[i], errs[i] = file.New(path).Key(t.Context()) })
	}
	wg.Wait()

	require.NoError(t, errors.Join(errs...))
	for _, key := range keys[1:] {
		assert.Equal(t, keys[0], key)
	}
	leftovers, err := filepath.Glob(filepath.Join(filepath.Dir(path), ".key-*"))
	require.NoError(t, err)
	assert.Empty(t, leftovers)
}

func TestKeyRefusesAKeyOfTheWrongSize(t *testing.T) {
	path := filepath.Join(t.TempDir(), "key")
	require.NoError(t, os.WriteFile(path, []byte("short"), 0o600))

	_, err := file.New(path).Key(t.Context())

	require.ErrorIs(t, err, keystore.ErrInvalidKey)
}

func TestKeyRefusesAKeyOthersCanRead(t *testing.T) {
	path := filepath.Join(t.TempDir(), "key")
	require.NoError(t, os.WriteFile(path, make([]byte, keystore.KeySize), 0o600))
	require.NoError(t, os.Chmod(path, 0o644))

	_, err := file.New(path).Key(t.Context())

	require.ErrorIs(t, err, keystore.ErrKeyExposed)
}

func TestKeyFailsWhenTheKeyIsUnreadable(t *testing.T) {
	path := filepath.Join(t.TempDir(), "key")
	require.NoError(t, os.WriteFile(path, make([]byte, keystore.KeySize), 0o600))
	require.NoError(t, os.Chmod(path, 0o200))

	_, err := file.New(path).Key(t.Context())

	require.ErrorContains(t, err, "read the key")
}

func TestKeyFailsWhenTheKeyIsAFolder(t *testing.T) {
	path := filepath.Join(t.TempDir(), "key")
	require.NoError(t, os.Mkdir(path, 0o700))

	_, err := file.New(path).Key(t.Context())

	require.Error(t, err)
}

func TestKeyFailsWhenTheDirectoryCannotBeCreated(t *testing.T) {
	parent := filepath.Join(t.TempDir(), "file")
	require.NoError(t, os.WriteFile(parent, nil, 0o600))

	_, err := file.New(filepath.Join(parent, "key")).Key(t.Context())

	require.Error(t, err)
}

func TestKeyFailsWhenTheDirectoryIsReadOnly(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	require.NoError(t, os.Mkdir(dir, 0o500))
	t.Cleanup(func() { _ = os.Chmod(dir, 0o700) })

	_, err := file.New(filepath.Join(dir, "key")).Key(t.Context())

	require.ErrorContains(t, err, "create the key")
}

func TestModuleProvidesTheKeyOfTheDataDirectory(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	var store keystore.KeyStore
	fxtest.New(t, fx.Supply(cfg, datadir.Lock{Dir: cfg.DataDir}), file.Module, fx.Populate(&store)).RequireStart().RequireStop()

	key, err := store.Key(t.Context())

	require.NoError(t, err)
	stored, err := os.ReadFile(cfg.KeyPath())
	require.NoError(t, err)
	assert.Equal(t, key, stored)
}
