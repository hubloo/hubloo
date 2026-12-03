package loopback_test

import (
	"net"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/transport/loopback"
	"github.com/hubloo/hubloo/internal/transport/transporttest"
)

func TestContract(t *testing.T) {
	transporttest.Run(t, func(*testing.T) transporttest.Subject {
		return transporttest.Subject{
			Transport: loopback.New("0"),
			Client: func(_ *testing.T, ln net.Listener) (*http.Client, string) {
				return &http.Client{}, "http://" + ln.Addr().String()
			},
		}
	})
}

func TestListensOnTheLoopbackOnly(t *testing.T) {
	ln, err := loopback.New("0").Listen(t.Context())
	require.NoError(t, err)
	t.Cleanup(func() { _ = ln.Close() })

	addr, ok := ln.Addr().(*net.TCPAddr)
	require.True(t, ok)
	assert.True(t, addr.IP.Equal(net.IPv4(127, 0, 0, 1)))
	assert.Equal(t, "http://127.0.0.1:7443", loopback.New("7443").Address())
}

func TestListenFailsOnAPortTaken(t *testing.T) {
	taken, err := (&net.ListenConfig{}).Listen(t.Context(), "tcp", "127.0.0.1:0")
	require.NoError(t, err)
	t.Cleanup(func() { _ = taken.Close() })
	_, port, err := net.SplitHostPort(taken.Addr().String())
	require.NoError(t, err)

	_, err = loopback.New(port).Listen(t.Context())

	require.ErrorContains(t, err, "listen on")
}

func TestPeerIsTheClientCloudflaredNames(t *testing.T) {
	tr := loopback.New("7443")
	r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/", nil)
	r.RemoteAddr = "127.0.0.1:50000"
	assert.Equal(t, transport.Peer{Address: "127.0.0.1"}, tr.Peer(r), "without the header, the connection")

	r.Header.Set("CF-Connecting-IP", "2001:db8::7")
	assert.Equal(t, transport.Peer{Address: "2001:db8::7"}, tr.Peer(r))

	r.Header.Set("CF-Connecting-IP", "not an address")
	r.RemoteAddr = "garbled"
	assert.Equal(t, transport.Peer{Address: "garbled"}, tr.Peer(r))
}

func TestModuleListensAtThePortOfTheNetworkAddress(t *testing.T) {
	var tr transport.Transport
	fxtest.New(t,
		fx.Supply(config.Config{NetworkAddress: "100.96.140.41:8443"}),
		loopback.Module,
		fx.Invoke(fx.Annotate(func(got transport.Transport) { tr = got }, fx.ParamTags(`name:"network"`))),
	).RequireStart().RequireStop()

	assert.Equal(t, "http://127.0.0.1:8443", tr.Address())

	err := fx.New(fx.NopLogger, fx.Supply(config.Config{NetworkAddress: "nonsense"}), loopback.Module,
		fx.Invoke(fx.Annotate(func(transport.Transport) {}, fx.ParamTags(`name:"network"`)))).Err()
	require.ErrorIs(t, err, config.ErrInvalid)
}
