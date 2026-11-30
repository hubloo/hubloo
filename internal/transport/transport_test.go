package transport_test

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

	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/transport/mocks"
	"github.com/hubloo/hubloo/internal/transport/unixsocket"
)

// noShutdown is the shutdowner of a test that never expects a shutdown.
type noShutdown struct{}

func (noShutdown) Shutdown(...fx.ShutdownOption) error { return errors.New("unexpected shutdown") }

func TestServeAnswersOnTheTransportUntilStopped(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "hub")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	path := filepath.Join(dir, "h.sock")
	lc := fxtest.NewLifecycle(t)
	handler := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { _, _ = io.WriteString(w, "pong") })

	transport.Serve(lc, noShutdown{}, unixsocket.New(path), handler, zerolog.Nop())
	lc.RequireStart()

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
	assert.Equal(t, "pong", string(body))

	lc.RequireStop()
}

func TestServeFailsToStartWhenTheTransportCannotListen(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "not-a-socket")
	require.NoError(t, os.WriteFile(path, nil, 0o600))
	lc := fxtest.NewLifecycle(t)

	transport.Serve(lc, noShutdown{}, unixsocket.New(path), http.NotFoundHandler(), zerolog.Nop())

	require.Error(t, lc.Start(t.Context()))
}

// brokenListener fails every Accept, as a listener whose socket broke.
type brokenListener struct{}

func (l brokenListener) Accept() (net.Conn, error) { return nil, errors.New("broken") }
func (l brokenListener) Close() error              { return nil }
func (l brokenListener) Addr() net.Addr            { return &net.UnixAddr{Name: "broken", Net: "unix"} }

func TestServeShutsTheProcessDownWhenTheServerFails(t *testing.T) {
	tr := mocks.NewTransport(t)
	tr.EXPECT().Listen(mock.Anything).Return(brokenListener{}, nil)
	tr.EXPECT().Address().Return("unix:broken")
	app := fxtest.New(t,
		fx.Supply(fx.Annotate(tr, fx.As(new(transport.Transport)))),
		fx.Supply(fx.Annotate(http.NotFoundHandler(), fx.As(new(http.Handler)))),
		fx.Supply(zerolog.Nop()),
		fx.Invoke(transport.Serve),
	)

	app.RequireStart()
	signal := <-app.Wait()
	app.RequireStop()

	assert.Equal(t, transport.ServeExitCode, signal.ExitCode)
}
