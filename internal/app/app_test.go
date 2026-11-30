package app_test

import (
	"bytes"
	"context"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/app"
	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/runner"
)

func dataDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "hub")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

func get(t *testing.T, socket string) int {
	t.Helper()
	client := http.Client{Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", socket)
		},
	}}
	req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, "http://hubloo/v1/health", nil)
	require.NoError(t, err)
	resp, err := client.Do(req)
	if err != nil {
		return 0
	}
	_ = resp.Body.Close()
	return resp.StatusCode
}

func TestRunServesTheHealthUntilCancelled(t *testing.T) {
	cfg := config.Config{DataDir: dataDir(t), LogLevel: "info"}
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)

	go func() { done <- app.Run(ctx, cfg, zerolog.Nop()) }()

	require.Eventually(t, func() bool { return get(t, cfg.SocketPath()) == http.StatusOK }, 5*time.Second, 20*time.Millisecond)
	cancel()
	require.NoError(t, <-done)
	for _, path := range []string{cfg.KeyPath(), cfg.DatabasePath()} {
		info, err := os.Stat(path)
		require.NoError(t, err)
		assert.Equal(t, os.FileMode(0o600), info.Mode().Perm(), path)
	}
}

func TestRunFailsWhenTheDatabaseCannotBeRead(t *testing.T) {
	cfg := config.Config{DataDir: dataDir(t)}
	require.NoError(t, os.WriteFile(cfg.DatabasePath(), []byte("not a database"), 0o600))

	err := app.Run(t.Context(), cfg, zerolog.Nop())

	require.ErrorContains(t, err, "open the database")
}

func TestRunFailsWhenTheSocketCannotOpen(t *testing.T) {
	dir := dataDir(t)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "hubloo.sock"), nil, 0o600))

	err := app.Run(t.Context(), config.Config{DataDir: dir}, zerolog.Nop())

	require.ErrorContains(t, err, "start the service")
}

func TestServeCommandRefusesAnUnknownLogLevel(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", dataDir(t))
	t.Setenv("LOG_LEVEL", "loud")
	cmd := app.ServeCommand(&bytes.Buffer{})
	cmd.SetContext(t.Context())

	err := cmd.RunE(cmd, nil)

	assert.ErrorContains(t, err, "log level")
}

func TestServeCommandRefusesABadConfiguration(t *testing.T) {
	t.Setenv("LOG_PRETTY", "maybe")
	cmd := app.ServeCommand(&bytes.Buffer{})
	cmd.SetContext(t.Context())

	require.Error(t, cmd.RunE(cmd, nil))
}

func TestServeCommandRunsUntilCancelled(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", dataDir(t))
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	cmd := app.ServeCommand(&bytes.Buffer{})
	cmd.SetContext(ctx)

	require.NoError(t, cmd.RunE(cmd, nil))
}

func TestModulesProvideTheCheckerAndTheLauncher(t *testing.T) {
	var checker compat.Checker
	var launcher runner.Launcher

	err := fx.ValidateApp(app.Modules(config.Config{DataDir: dataDir(t)}, zerolog.Nop()),
		fx.Populate(&checker, &launcher))

	require.NoError(t, err)
}
