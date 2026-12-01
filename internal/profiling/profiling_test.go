package profiling_test

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/profiling"
	"github.com/hubloo/hubloo/internal/transport/mocks"
)

// shortDir returns a directory whose path is short enough for a Unix socket.
func shortDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "pprof")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

// get reads a path of the server listening on the Unix socket at socket.
func get(t *testing.T, socket, path string) (int, string) {
	t.Helper()
	client := &http.Client{Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", socket)
		},
	}}
	req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, "http://profiles"+path, nil)
	require.NoError(t, err)
	resp, err := client.Do(req)
	require.NoError(t, err)
	defer func() { _ = resp.Body.Close() }()
	body, err := io.ReadAll(resp.Body)
	require.NoError(t, err)
	return resp.StatusCode, string(body)
}

func TestTheModuleServesTheProfilesOnTheSocketOfItsOwnerWhenAsked(t *testing.T) {
	cfg := config.Config{DataDir: shortDir(t), Pprof: true}
	app := fxtest.New(t, fx.Supply(cfg, zerolog.Nop()), profiling.Module)
	app.RequireStart()

	status, body := get(t, cfg.PprofSocketPath(), "/debug/pprof/goroutine?debug=1")
	info, err := os.Stat(cfg.PprofSocketPath())

	require.NoError(t, err)
	assert.Equal(t, http.StatusOK, status)
	assert.Contains(t, body, "goroutine profile")
	assert.Equal(t, os.FileMode(0o600), info.Mode().Perm())
	app.RequireStop()
	_, err = os.Stat(cfg.PprofSocketPath())
	require.ErrorIs(t, err, os.ErrNotExist)
}

func TestTheModuleOpensNothingByDefault(t *testing.T) {
	cfg := config.Config{DataDir: shortDir(t)}
	app := fxtest.New(t, fx.Supply(cfg, zerolog.Nop()), profiling.Module)
	app.RequireStart()
	defer app.RequireStop()

	entries, err := os.ReadDir(cfg.DataDir)

	require.NoError(t, err)
	assert.Empty(t, entries)
}

func TestServeFailsToStartWhenTheTransportCannotListen(t *testing.T) {
	lc := fxtest.NewLifecycle(t)
	tr := mocks.NewTransport(t)
	tr.EXPECT().Listen(mock.Anything).Return(nil, errors.New("taken"))
	tr.EXPECT().Address().Return("unix:" + filepath.Join("/nowhere", "pprof.sock"))

	profiling.Serve(lc, tr, zerolog.Nop())

	require.ErrorContains(t, lc.Start(t.Context()), "listen for the profiles")
}
