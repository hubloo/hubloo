package app

import (
	"fmt"
	"net/http"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/stream"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/transport/loopback"
	"github.com/hubloo/hubloo/internal/transport/mtls"
)

// SocketListener is the listener of the Unix socket: the API acting for the default user, and the
// administration.
func SocketListener(t transport.Transport, handler http.Handler) transport.Listener {
	return transport.Listener{Name: "socket", Transport: t, Handler: handler}
}

// NetworkListener is the listener of the network: the API acting for the person who signed each
// request, and the pairing.
func NetworkListener(t transport.Transport, handler http.Handler) transport.Listener {
	return transport.Listener{Name: "network", Transport: t, Handler: handler}
}

// listeners serves the socket, and the network in the mode cfg configures; a mode the service does
// not know stops the start.
func listeners(cfg config.Config) fx.Option {
	socket := fx.Provide(fx.Annotate(SocketListener,
		fx.ParamTags(``, `name:"socket"`), fx.ResultTags(`group:"listeners"`)))
	network := fx.Provide(fx.Annotate(NetworkListener,
		fx.ParamTags(`name:"network"`, `name:"network"`), fx.ResultTags(`group:"listeners"`)))
	switch cfg.Network {
	case "", config.NetworkOff:
		return socket
	case config.NetworkMTLS:
		return fx.Options(socket, mtls.Module, network)
	case config.NetworkCloudflare:
		return fx.Options(socket, loopback.Module, network)
	default:
		return fx.Error(fmt.Errorf("%w: HUBLOO_NETWORK is %q", config.ErrInvalid, cfg.Network))
	}
}

// streams is the stream every listener shares, so that closing the streams of a person closes
// them whichever listener opened them. It acts for the user the handler of each listener resolved
// before it, never for one of its own.
var streams = fx.Module("streams",
	fx.Decorate(func(identity.Identity) identity.Identity { return identity.Resolved() }),
	stream.Module,
)
