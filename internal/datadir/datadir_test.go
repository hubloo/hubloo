package datadir_test

import (
	"io/fs"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/datadir"
)

func hold(t *testing.T, cfg config.Config) *fxtest.Lifecycle {
	t.Helper()
	lc := fxtest.NewLifecycle(t)
	lock, err := datadir.New(lc, cfg)
	require.NoError(t, err)
	assert.Equal(t, cfg.DataDir, lock.Dir)
	lc.RequireStart()
	return lc
}

func TestNewCreatesTheDirectoryForItsOwnerOnly(t *testing.T) {
	cfg := config.Config{DataDir: filepath.Join(t.TempDir(), "data")}

	lc := hold(t, cfg)
	defer lc.RequireStop()

	info, err := os.Stat(cfg.DataDir)
	require.NoError(t, err)
	assert.Equal(t, fs.FileMode(0o700), info.Mode().Perm())
}

func TestNewTightensAnExistingDirectory(t *testing.T) {
	cfg := config.Config{DataDir: filepath.Join(t.TempDir(), "data")}
	require.NoError(t, os.Mkdir(cfg.DataDir, 0o755)) //nolint:gosec // the loose mode is what the test fixes

	lc := hold(t, cfg)
	defer lc.RequireStop()

	info, err := os.Stat(cfg.DataDir)
	require.NoError(t, err)
	assert.Equal(t, fs.FileMode(0o700), info.Mode().Perm())
}

func TestNewRefusesADirectoryAnotherServiceHolds(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	lc := hold(t, cfg)
	defer lc.RequireStop()

	_, err := datadir.New(fxtest.NewLifecycle(t), cfg)

	require.ErrorIs(t, err, datadir.ErrServiceRunning)
	require.ErrorContains(t, err, "another hubloo service is running")
}

func TestNewTakesOverOnceTheOtherServiceStops(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	hold(t, cfg).RequireStop()

	hold(t, cfg).RequireStop()
}

func TestNewFailsWhenTheDirectoryCannotBeCreated(t *testing.T) {
	file := filepath.Join(t.TempDir(), "file")
	require.NoError(t, os.WriteFile(file, nil, 0o600))

	_, err := datadir.New(fxtest.NewLifecycle(t), config.Config{DataDir: filepath.Join(file, "data")})

	require.ErrorContains(t, err, "create the data directory")
}

func TestNewFailsWhenTheLockCannotOpen(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	require.NoError(t, os.Mkdir(cfg.LockPath(), 0o700))

	_, err := datadir.New(fxtest.NewLifecycle(t), cfg)

	require.ErrorContains(t, err, "open the lock of the data directory")
}
