// Package loopback is the transport of the network behind Cloudflare: plain HTTP on 127.0.0.1, at
// the port of the network address, for cloudflared on the same machine, which terminates TLS in
// front of it (docs/remote.md).
package loopback

import (
	"context"
	"fmt"
	"net"
	"net/http"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/transport"
)

// Module provides the transport of the network listener, named network, on 127.0.0.1 at the port
// of the network address of the configuration.
var Module = fx.Module("loopback", fx.Provide(fx.Annotate(
	func(cfg config.Config) (transport.Transport, error) {
		port, err := cfg.NetworkPort()
		if err != nil {
			return nil, err //nolint:wrapcheck // already says what failed
		}
		return New(port), nil
	},
	fx.ResultTags(`name:"network"`),
)))

// clientAddressHeader is the header cloudflared gives the address of the client in.
const clientAddressHeader = "CF-Connecting-IP"

type loopback struct {
	address string
}

// New returns the transport listening on 127.0.0.1 at port.
func New(port string) transport.Transport {
	return &loopback{address: net.JoinHostPort("127.0.0.1", port)}
}

func (l *loopback) Address() string {
	return "http://" + l.address
}

func (l *loopback) Listen(ctx context.Context) (net.Listener, error) {
	ln, err := (&net.ListenConfig{}).Listen(ctx, "tcp", l.address)
	if err != nil {
		return nil, fmt.Errorf("listen on %s: %w", l.address, err)
	}
	return ln, nil
}

// Peer tells the address of the client cloudflared gives, since only cloudflared reaches the
// loopback; the address of the connection when it gives none. The connection certifies no key.
func (l *loopback) Peer(r *http.Request) transport.Peer {
	if ip := net.ParseIP(r.Header.Get(clientAddressHeader)); ip != nil {
		return transport.Peer{Address: ip.String()}
	}
	if host, _, err := net.SplitHostPort(r.RemoteAddr); err == nil {
		return transport.Peer{Address: host}
	}
	return transport.Peer{Address: r.RemoteAddr}
}
