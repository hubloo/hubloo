package machine_test

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

func named(name string) machine.Hostname { return func() (string, error) { return name, nil } }

func TestGetCreatesAndKeepsTheIdentifier(t *testing.T) {
	cfg := config.Config{DataDir: filepath.Join(t.TempDir(), "data")}
	svc := machine.NewMachineServiceWithHostname(cfg, named("studio.local"))

	first, err := svc.Get(t.Context())
	require.NoError(t, err)
	second, err := machine.NewMachineServiceWithHostname(cfg, named("studio.local")).Get(t.Context())
	require.NoError(t, err)

	assert.True(t, id.HasPrefix(first.GetId(), "mch"))
	assert.Equal(t, first.GetId(), second.GetId())
	assert.Equal(t, "studio", first.GetName())
	assert.Equal(t, runtime.GOOS, first.GetOs())
	assert.Equal(t, runtime.GOARCH, first.GetArch())
	assert.Equal(t, []string{"v1"}, first.GetApiVersions())
	info, err := os.Stat(filepath.Join(cfg.DataDir, "machine-id"))
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o600), info.Mode().Perm())
}

func TestGetRefusesACorruptIdentifier(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	require.NoError(t, os.WriteFile(filepath.Join(cfg.DataDir, "machine-id"), []byte("nope"), 0o600))

	_, err := machine.NewMachineServiceWithHostname(cfg, named("x")).Get(t.Context())

	require.ErrorContains(t, err, "holds no machine identifier")
}

func TestGetFailsWithoutAName(t *testing.T) {
	svc := machine.NewMachineServiceWithHostname(config.Config{DataDir: t.TempDir()},
		func() (string, error) { return "", errors.New("no name") })

	_, err := svc.Get(t.Context())

	require.ErrorContains(t, err, "name of the machine")
}

func TestGetFailsWhenTheDataDirectoryCannotBeCreated(t *testing.T) {
	file := filepath.Join(t.TempDir(), "file")
	require.NoError(t, os.WriteFile(file, nil, 0o600))

	_, err := machine.NewMachineServiceWithHostname(config.Config{DataDir: filepath.Join(file, "data")}, named("x")).Get(t.Context())

	require.Error(t, err)
}

func TestNewMachineServiceReadsTheHostname(t *testing.T) {
	got, err := machine.NewMachineService(config.Config{DataDir: t.TempDir()}).Get(t.Context())

	require.NoError(t, err)
	assert.NotEmpty(t, got.GetName())
}
