package colony_test

import (
	"net"
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/worksite/colony"
)

// serveColony serves version as the answer of GET /v1/version of a service of Colony on a new
// root, and returns the root.
func serveColony(t *testing.T, version string) string {
	t.Helper()
	// A Unix socket needs a short path, which the temporary directory of macOS is not.
	root, err := os.MkdirTemp("/tmp", "colony")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(root) })
	require.NoError(t, os.Mkdir(filepath.Join(root, "colony"), 0o700))
	listener, err := (&net.ListenConfig{}).Listen(t.Context(), "unix", filepath.Join(root, "colony", "colony.sock"))
	require.NoError(t, err)
	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/version", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(version))
	})
	server := &http.Server{Handler: mux, ReadHeaderTimeout: timeout}
	go func() { _ = server.Serve(listener) }()
	t.Cleanup(func() { _ = server.Close() })
	return root
}

func TestConnectClientReadsTheVersionOfTheRootOfTheUser(t *testing.T) {
	t.Parallel()
	root := serveColony(t, `{"version":"v0.1.0","api_versions":["v1"]}`)
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=/elsewhere", "COLONY_ROOT=" + root})
	require.NoError(t, err)

	version, err := service.Version(t.Context())

	require.NoError(t, err)
	assert.Equal(t, colony.Version{Version: "v0.1.0", APIs: []string{"v1"}}, version,
		"this client gives no environments yet")
}

func TestConnectClientOfAnIncompatibleColony(t *testing.T) {
	t.Parallel()
	root := serveColony(t, `{"version":"v9.0.0","api_versions":["v2"]}`)
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=" + root})
	require.NoError(t, err)

	version, err := service.Version(t.Context())

	require.ErrorIs(t, err, colony.ErrIncompatibleAPI)
	assert.Equal(t, "v9.0.0", version.Version)
}

func TestConnectClientOfAColonyNotRunning(t *testing.T) {
	t.Parallel()
	root, err := os.MkdirTemp("/tmp", "colony")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(root) })
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=" + root})
	require.NoError(t, err)

	_, err = service.Version(t.Context())

	assert.ErrorIs(t, err, colony.ErrUnreachable, "without a program, nothing starts it")
}

func TestConnectClientOfARootColonyRefuses(t *testing.T) {
	t.Parallel()
	_, err := colony.ConnectClient("", []string{"COLONY_ROOT=relative/root"})

	assert.ErrorIs(t, err, colony.ErrUnreachable)
}

func TestTheClientGivesNoEnvironmentsYet(t *testing.T) {
	t.Parallel()
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=/tmp/none"})
	require.NoError(t, err)

	_, err = service.AddRepository(t.Context(), "git@github.com:acme/shop.git")
	require.ErrorIs(t, err, colony.ErrIncompatibleAPI)
	_, err = service.CreateEnvironment(t.Context(), colony.NewEnvironment{Name: "ses-one"})
	require.ErrorIs(t, err, colony.ErrIncompatibleAPI)
	_, err = service.Environment(t.Context(), "ses-one")
	require.ErrorIs(t, err, colony.ErrIncompatibleAPI)
	require.ErrorIs(t, service.RemoveEnvironment(t.Context(), "ses-one", false), colony.ErrIncompatibleAPI)
	service.Close()
}
