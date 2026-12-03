package transport_test

import (
	"bufio"
	"bytes"
	"context"
	"crypto/tls"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/transport/mocks"
	"github.com/hubloo/hubloo/internal/transport/unixsocket"
)

// noShutdown is the shutdowner of a test that never expects a shutdown.
type noShutdown struct{}

func (noShutdown) Shutdown(...fx.ShutdownOption) error { return errors.New("unexpected shutdown") }

func shortDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "hub")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

func get(t *testing.T, path string) string {
	t.Helper()
	client := http.Client{Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", path)
		},
	}}
	req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, "http://hubloo/", nil)
	require.NoError(t, err)
	resp, err := client.Do(req)
	require.NoError(t, err)
	body, err := io.ReadAll(resp.Body)
	require.NoError(t, err)
	require.NoError(t, resp.Body.Close())
	return string(body)
}

func TestServeAnswersOnTheTransportUntilStopped(t *testing.T) {
	path := filepath.Join(shortDir(t), "h.sock")
	lc := fxtest.NewLifecycle(t)
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "pong from "+transport.PeerFrom(r.Context()).Address)
	})
	var logs bytes.Buffer

	transport.Serve(lc, noShutdown{}, transport.Listener{Name: "socket", Transport: unixsocket.New(path), Handler: handler}, zerolog.New(&logs))
	lc.RequireStart()

	assert.Equal(t, "pong from local", get(t, path), "the handler reads the peer the transport tells")
	assert.Contains(t, logs.String(), `"listener":"socket"`)
	assert.Contains(t, logs.String(), `"message":"listening"`)
	lc.RequireStop()
}

func TestServeFailsToStartWhenTheTransportCannotListen(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "not-a-socket")
	require.NoError(t, os.WriteFile(path, nil, 0o600))
	lc := fxtest.NewLifecycle(t)

	transport.Serve(lc, noShutdown{}, transport.Listener{Transport: unixsocket.New(path), Handler: http.NotFoundHandler()}, zerolog.Nop())

	require.Error(t, lc.Start(t.Context()))
}

// brokenListener fails every Accept, as a listener whose socket broke.
type brokenListener struct{}

func (l brokenListener) Accept() (net.Conn, error) { return nil, errors.New("broken") }
func (l brokenListener) Close() error              { return nil }
func (l brokenListener) Addr() net.Addr            { return &net.UnixAddr{Name: "broken", Net: "unix"} }

// listener provides l in the group of the listeners.
func listener(l transport.Listener) fx.Option {
	return fx.Supply(fx.Annotate(l, fx.ResultTags(`group:"listeners"`)))
}

func TestModuleServesEveryListener(t *testing.T) {
	dir := shortDir(t)
	first, second := filepath.Join(dir, "a.sock"), filepath.Join(dir, "b.sock")
	answer := func(text string) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { _, _ = io.WriteString(w, text) })
	}
	app := fxtest.New(t,
		fx.Supply(zerolog.Nop()),
		listener(transport.Listener{Name: "socket", Transport: unixsocket.New(first), Handler: answer("first")}),
		listener(transport.Listener{Name: "network", Transport: unixsocket.New(second), Handler: answer("second")}),
		transport.Module,
	)

	app.RequireStart()
	defer app.RequireStop()

	assert.Equal(t, "first", get(t, first), "each listener its own handler")
	assert.Equal(t, "second", get(t, second))
}

func TestModuleShutsTheProcessDownWhenAnyServerFails(t *testing.T) {
	healthy := filepath.Join(shortDir(t), "h.sock")
	broken := mocks.NewTransport(t)
	broken.EXPECT().Listen(mock.Anything).Return(brokenListener{}, nil)
	broken.EXPECT().Address().Return("tcp:broken")
	app := fxtest.New(t,
		fx.Supply(zerolog.Nop()),
		listener(transport.Listener{Name: "socket", Transport: unixsocket.New(healthy), Handler: http.NotFoundHandler()}),
		listener(transport.Listener{Name: "network", Transport: broken, Handler: http.NotFoundHandler()}),
		transport.Module,
	)

	app.RequireStart()
	signal := <-app.Wait()
	app.RequireStop()

	assert.Equal(t, transport.ServeExitCode, signal.ExitCode)
}

func TestPeerFromAContextWithoutAPeerCertifiesNothing(t *testing.T) {
	assert.Equal(t, transport.Peer{}, transport.PeerFrom(t.Context()))
	peer := transport.Peer{Address: "203.0.113.7", Certified: true, Key: []byte{1}}
	assert.Equal(t, peer, transport.PeerFrom(transport.WithPeer(t.Context(), peer)))
}

func TestServeLogsWhatTheServerReports(t *testing.T) {
	broken := mocks.NewTransport(t)
	broken.EXPECT().Listen(mock.Anything).Return(&handshakeFailures{}, nil)
	broken.EXPECT().Address().Return("tcp:broken")
	broken.EXPECT().Peer(mock.Anything).Return(transport.Peer{}).Maybe()
	lc := fxtest.NewLifecycle(t)
	var logs syncBuffer
	panics := http.HandlerFunc(func(http.ResponseWriter, *http.Request) { panic("boom") })

	transport.Serve(lc, noShutdown{}, transport.Listener{Name: "network", Transport: broken, Handler: panics},
		zerolog.New(&logs).Level(zerolog.DebugLevel))
	lc.RequireStart()
	defer lc.RequireStop()

	require.Eventually(t, func() bool {
		text := logs.String()
		return strings.Contains(text, `"level":"debug","listener":"network","report":"http: TLS handshake error`) &&
			strings.Contains(text, `"level":"error","listener":"network","report":"http: panic serving`)
	}, 5*time.Second, 10*time.Millisecond, logs.String())
}

// handshakeFailures hands out a connection whose TLS handshake fails, then one that asks for a
// route, then nothing more.
type handshakeFailures struct {
	mu     sync.Mutex
	served int
	closed chan struct{}
}

func (l *handshakeFailures) Accept() (net.Conn, error) {
	l.mu.Lock()
	if l.closed == nil {
		l.closed = make(chan struct{})
	}
	l.served++
	served, closed := l.served, l.closed
	l.mu.Unlock()
	switch served {
	case 1:
		server, client := net.Pipe()
		go func() { _, _ = client.Write([]byte("not a hello")); _ = client.Close() }()
		return tls.Server(server, &tls.Config{MinVersion: tls.VersionTLS13}), nil
	case 2:
		server, client := net.Pipe()
		go func() {
			_, _ = client.Write([]byte("GET / HTTP/1.1\r\nHost: h\r\n\r\n"))
			_, _ = io.Copy(io.Discard, client)
		}()
		return server, nil
	default:
		<-closed
		return nil, net.ErrClosed
	}
}

func (l *handshakeFailures) Close() error {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.closed == nil {
		l.closed = make(chan struct{})
	}
	select {
	case <-l.closed:
	default:
		close(l.closed)
	}
	return nil
}

func (l *handshakeFailures) Addr() net.Addr { return &net.TCPAddr{} }

// syncBuffer holds the logs the server writes while the test reads them.
type syncBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *syncBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p) //nolint:wrapcheck // a buffer
}

func (b *syncBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

// dialServed starts Serve on a Unix socket with handler and returns a raw connection to it.
func dialServed(t *testing.T, handler http.Handler) net.Conn {
	t.Helper()
	path := filepath.Join(shortDir(t), "h.sock")
	lc := fxtest.NewLifecycle(t)
	transport.Serve(lc, noShutdown{}, transport.Listener{Name: "network", Transport: unixsocket.New(path), Handler: handler}, zerolog.Nop())
	lc.RequireStart()
	t.Cleanup(lc.RequireStop)
	conn, err := (&net.Dialer{}).DialContext(t.Context(), "unix", path)
	require.NoError(t, err)
	t.Cleanup(func() { _ = conn.Close() })
	return conn
}

func TestServeHandsOptionsStarToTheHandler(t *testing.T) {
	conn := dialServed(t, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
	}))

	_, err := io.WriteString(conn, "OPTIONS * HTTP/1.1\r\nHost: h\r\n\r\n")
	require.NoError(t, err)
	resp, err := http.ReadResponse(bufio.NewReader(conn), nil)
	require.NoError(t, err)
	_ = resp.Body.Close()

	assert.Equal(t, http.StatusUnauthorized, resp.StatusCode, "the handler answers, not net/http")
}

func TestServeClosesAConnectionLeftIdle(t *testing.T) {
	t.Cleanup(transport.SetIdleTimeout(50 * time.Millisecond))
	conn := dialServed(t, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	_, err := io.WriteString(conn, "GET / HTTP/1.1\r\nHost: h\r\n\r\n")
	require.NoError(t, err)
	reader := bufio.NewReader(conn)
	resp, err := http.ReadResponse(reader, nil)
	require.NoError(t, err)
	_ = resp.Body.Close()
	require.Equal(t, http.StatusNoContent, resp.StatusCode)
	require.NoError(t, conn.SetReadDeadline(time.Now().Add(5*time.Second)))

	_, err = reader.ReadByte()

	require.ErrorIs(t, err, io.EOF, "the server closed the connection kept alive once idle")
}
