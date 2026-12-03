package install_test

import (
	"bytes"
	"testing"

	"github.com/spf13/cobra"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/install"
	installmocks "github.com/hubloo/hubloo/internal/install/mocks"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// commands returns the commands, whose manager is m, as the program holds them.
func commands(t *testing.T, m install.ServiceManager) *cobra.Command {
	t.Helper()
	root := &cobra.Command{Use: "hubloo", SilenceUsage: true, SilenceErrors: true}
	root.AddCommand(install.Commands(func(home string, uid int, _ system.System) install.ServiceManager {
		assert.NotEmpty(t, home)
		assert.GreaterOrEqual(t, uid, 0)
		return m
	})...)
	return root
}

func TestInstallCommandRefusesAnUnknownNetwork(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	root := commands(t, installmocks.NewServiceManager(t))
	root.SetArgs([]string{"install", "--network", "tailscale", "--address", ":7443"})
	root.SetContext(t.Context())

	require.ErrorIs(t, root.Execute(), install.ErrInvalidNetwork)
}

func TestUninstallCommandRemovesTheJob(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	m := installmocks.NewServiceManager(t)
	m.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
	m.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
	m.EXPECT().Undefine(mock.Anything, install.Label).Return(nil)
	root := commands(t, m)
	var out bytes.Buffer
	root.SetOut(&out)
	root.SetArgs([]string{"uninstall"})
	root.SetContext(t.Context())

	require.NoError(t, root.Execute())

	assert.Contains(t, out.String(), "removed the job com.hubloo.service")
}

func TestCommandsNeedAHome(t *testing.T) {
	t.Setenv("HOME", "")
	for _, args := range [][]string{{"install"}, {"uninstall"}} {
		root := commands(t, installmocks.NewServiceManager(t))
		root.SetArgs(args)
		root.SetContext(t.Context())

		require.ErrorContains(t, root.Execute(), "find the home directory")
	}
}
