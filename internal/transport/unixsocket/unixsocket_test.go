package unixsocket_test

import (
	"io/fs"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/datadir"
	"github.com/hubloo/hubloo/internal/transport/unixsocket"
)

// shortDir returns a directory whose paths stay under the length limit of a Unix socket.
func shortDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "hub")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

func TestListenOpensASocketForItsOwnerOnly(t *testing.T) {
	path := filepath.Join(shortDir(t), "data", "h.sock")
	tr := unixsocket.New(path)

	ln, err := tr.Listen(t.Context())
	require.NoError(t, err)
	t.Cleanup(func() { _ = ln.Close() })

	info, err := os.Stat(path)
	require.NoError(t, err)
	assert.NotZero(t, info.Mode()&fs.ModeSocket)
	assert.Equal(t, fs.FileMode(0o600), info.Mode().Perm())
	dir, err := os.Stat(filepath.Dir(path))
	require.NoError(t, err)
	assert.Equal(t, fs.FileMode(0o700), dir.Mode().Perm())
	assert.Equal(t, "unix:"+path, tr.Address())
}

func TestListenReplacesAStaleSocket(t *testing.T) {
	path := filepath.Join(shortDir(t), "h.sock")
	stale, err := (&net.ListenConfig{}).Listen(t.Context(), "unix", path)
	require.NoError(t, err)
	// A crashed run leaves its socket file behind: keep the file, drop the listener.
	stale.(*net.UnixListener).SetUnlinkOnClose(false)
	require.NoError(t, stale.Close())

	ln, err := unixsocket.New(path).Listen(t.Context())

	require.NoError(t, err)
	_ = ln.Close()
}

func TestListenRefusesToRemoveASocketThatAnswers(t *testing.T) {
	path := filepath.Join(shortDir(t), "h.sock")
	first, err := unixsocket.New(path).Listen(t.Context())
	require.NoError(t, err)
	t.Cleanup(func() { _ = first.Close() })

	_, err = unixsocket.New(path).Listen(t.Context())

	require.ErrorIs(t, err, datadir.ErrServiceRunning)
	require.ErrorContains(t, err, "another hubloo service answers")
	conn, err := (&net.Dialer{}).DialContext(t.Context(), "unix", path)
	require.NoError(t, err, "the first keeps its socket")
	_ = conn.Close()
}

func TestListenTakesOverOnceTheFirstServiceStops(t *testing.T) {
	path := filepath.Join(shortDir(t), "h.sock")
	first, err := unixsocket.New(path).Listen(t.Context())
	require.NoError(t, err)
	require.NoError(t, first.Close())

	second, err := unixsocket.New(path).Listen(t.Context())

	require.NoError(t, err)
	_ = second.Close()
}

func TestListenRefusesToRemoveAFile(t *testing.T) {
	path := filepath.Join(shortDir(t), "h.sock")
	require.NoError(t, os.WriteFile(path, []byte("keep"), 0o600))

	_, err := unixsocket.New(path).Listen(t.Context())

	require.ErrorContains(t, err, "is not a socket")
}

func TestListenFailsWhenTheDirectoryCannotBeCreated(t *testing.T) {
	file := filepath.Join(shortDir(t), "file")
	require.NoError(t, os.WriteFile(file, nil, 0o600))

	_, err := unixsocket.New(filepath.Join(file, "h.sock")).Listen(t.Context())

	require.ErrorContains(t, err, "create the directory of the socket")
}

func TestListenFailsOnAPathTooLongForASocket(t *testing.T) {
	long := filepath.Join(shortDir(t), strings.Repeat("d", 120), "h.sock")

	_, err := unixsocket.New(long).Listen(t.Context())

	require.ErrorContains(t, err, "open the socket")
}
