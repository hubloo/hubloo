package unixsocket_test

import (
	"context"
	"errors"
	"io"
	"io/fs"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/datadir"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/transport/transporttest"
	"github.com/hubloo/hubloo/internal/transport/unixsocket"
)

func TestContract(t *testing.T) {
	transporttest.Run(t, func(t *testing.T) transporttest.Subject {
		path := filepath.Join(shortDir(t), "h.sock")
		return transporttest.Subject{
			Transport: unixsocket.New(path),
			Client: func(*testing.T, net.Listener) (*http.Client, string) {
				return &http.Client{Transport: &http.Transport{
					DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
						return (&net.Dialer{}).DialContext(ctx, "unix", path)
					},
				}}, "http://hubloo"
			},
		}
	})
}

func TestPeerIsTheOwnerOfTheService(t *testing.T) {
	peer := unixsocket.New("/tmp/h.sock").Peer(httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/", nil))

	assert.Equal(t, transport.Peer{Address: "local"}, peer)
}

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

// serve accepts the connections of ln until it closes and hands them to accepted.
func serve(t *testing.T, ln net.Listener) <-chan net.Conn {
	t.Helper()
	accepted := make(chan net.Conn, 1)
	go func() {
		defer close(accepted)
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			accepted <- conn
		}
	}()
	t.Cleanup(func() { _ = ln.Close() })
	return accepted
}

func dial(t *testing.T, path string) net.Conn {
	t.Helper()
	client, err := (&net.Dialer{}).DialContext(t.Context(), "unix", path)
	require.NoError(t, err)
	t.Cleanup(func() { _ = client.Close() })
	return client
}

func TestAcceptHandsOutTheConnectionsOfTheSameUser(t *testing.T) {
	path := filepath.Join(shortDir(t), "h.sock")
	ln, err := unixsocket.New(path).Listen(t.Context())
	require.NoError(t, err)
	accepted := serve(t, ln)

	dial(t, path)

	select {
	case conn := <-accepted:
		uid, err := unixsocket.PeerUID(conn)
		require.NoError(t, err)
		assert.Equal(t, os.Getuid(), uid)
		_ = conn.Close()
	case <-t.Context().Done():
		t.Fatal("the connection was never accepted")
	}
}

// requireRefused fails unless the service closes the connection of client without handing it out.
func requireRefused(t *testing.T, client net.Conn, accepted <-chan net.Conn) {
	t.Helper()
	_, err := client.Read(make([]byte, 1))
	require.ErrorIs(t, err, io.EOF)
	select {
	case conn := <-accepted:
		t.Fatalf("the connection was handed out: %v", conn.RemoteAddr())
	default:
	}
}

func TestAcceptClosesTheConnectionsOfAnotherUser(t *testing.T) {
	path := filepath.Join(shortDir(t), "h.sock")
	ln, err := unixsocket.New(path).Listen(t.Context())
	require.NoError(t, err)
	accepted := serve(t, unixsocket.WithPeer(ln, os.Getuid()+1, unixsocket.PeerUID))

	requireRefused(t, dial(t, path), accepted)
}

func TestAcceptClosesAConnectionWhosePeerCannotBeRead(t *testing.T) {
	path := filepath.Join(shortDir(t), "h.sock")
	ln, err := unixsocket.New(path).Listen(t.Context())
	require.NoError(t, err)
	unreadable := func(net.Conn) (int, error) { return 0, errors.New("unreadable") }
	accepted := serve(t, unixsocket.WithPeer(ln, os.Getuid(), unreadable))

	requireRefused(t, dial(t, path), accepted)
}

func TestPeerUIDRefusesAConnectionOtherThanUnix(t *testing.T) {
	client, server := net.Pipe()
	t.Cleanup(func() { _ = client.Close(); _ = server.Close() })

	_, err := unixsocket.PeerUID(server)

	require.Error(t, err)
}

func TestPeerUIDFailsOnAClosedConnection(t *testing.T) {
	path := filepath.Join(shortDir(t), "h.sock")
	ln, err := unixsocket.New(path).Listen(t.Context())
	require.NoError(t, err)
	t.Cleanup(func() { _ = ln.Close() })
	conn := dial(t, path)
	require.NoError(t, conn.Close())

	_, err = unixsocket.PeerUID(conn)

	require.ErrorContains(t, err, "reach the socket of the connection")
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
