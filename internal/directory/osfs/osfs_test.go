package osfs_test

import (
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/directory"
	"github.com/hubloo/hubloo/internal/directory/directorytest"
	"github.com/hubloo/hubloo/internal/directory/osfs"
)

func TestContract(t *testing.T) {
	directorytest.Run(t, func(_ *testing.T, home string) directory.Disk {
		return osfs.NewWithHome(home)
	})
}

func TestTheHomeIsCleaned(t *testing.T) {
	home := t.TempDir()

	got, err := osfs.NewWithHome(home+"/").List(t.Context(), "")

	require.NoError(t, err)
	assert.Equal(t, home, got.Path)
}

func TestAnUnknownHomeCannotBeListed(t *testing.T) {
	for _, home := range []string{"", "relative/home"} {
		_, err := osfs.NewWithHome(home).List(t.Context(), "")

		require.ErrorContains(t, err, "home directory", "%q", home)
		require.NotErrorIs(t, err, directory.ErrInvalidPath, "the path asked for is not at fault")
	}
}

func TestModuleProvidesTheDiskOfTheHomeOfTheAccount(t *testing.T) {
	home := t.TempDir()
	var disk directory.Disk
	fxtest.New(t, fx.Supply(config.Config{HomeDir: home}), osfs.Module, fx.Populate(&disk)).RequireStart().RequireStop()

	got, err := disk.List(t.Context(), "")

	require.NoError(t, err)
	assert.Equal(t, filepath.Clean(home), got.Path)
}
