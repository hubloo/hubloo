// Package transport serves the listeners of the service: each a transport clients reach the
// service through, and the handler that serves what it accepts.
package transport

import (
	"context"
	"errors"
	"fmt"
	stdlog "log"
	"net"
	"net/http"
	"strings"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"
)

// Transport opens the listener clients reach the service through: a Unix socket, or a network
// address.
type Transport interface {
	// Listen opens the listener.
	Listen(ctx context.Context) (net.Listener, error)
	// Address names where the service listens, for the logs.
	Address() string
	// Peer tells what the connection of r, a request served on a listener of Listen, says of its
	// client.
	Peer(r *http.Request) Peer
}

// Peer is what the connection of a request says of its client, before any route reads the request.
type Peer struct {
	// Address is where the client connects from, for the limits of the routes served without
	// identity.
	Address string
	// Certified tells whether the transport certifies the key of its clients at the connection,
	// as mtls does: a request on such a transport acts for Key alone, and for no key when Key is
	// nil.
	Certified bool
	// Key is the DER of the SubjectPublicKeyInfo of the key the connection proved its client holds;
	// nil when it proved none.
	Key []byte
}

// peerKey is the key of the Peer in the context of a request.
type peerKey struct{}

// WithPeer returns ctx carrying the peer of a request.
func WithPeer(ctx context.Context, peer Peer) context.Context {
	return context.WithValue(ctx, peerKey{}, peer)
}

// PeerFrom returns the peer Serve put in the context of a request; the zero Peer when there is
// none, which certifies nothing.
func PeerFrom(ctx context.Context) Peer {
	peer, _ := ctx.Value(peerKey{}).(Peer)
	return peer
}

// Listener is a way into the service: the transport it accepts connections on and the handler that
// serves them, built with the identity of that way in. The trust of one listener never reaches
// another: each has its own handler.
type Listener struct {
	// Name names the listener in the logs: socket, network.
	Name      string
	Transport Transport
	Handler   http.Handler
}

// Listeners are the listeners the modules of the service provide in the group "listeners".
type Listeners struct {
	fx.In

	Listeners []Listener `group:"listeners"`
}

// Module serves every listener of the group "listeners" for the life of the process.
var Module = fx.Module("transport", fx.Invoke(func(
	lc fx.Lifecycle, shutdowner fx.Shutdowner, in Listeners, log zerolog.Logger,
) {
	for _, l := range in.Listeners {
		Serve(lc, shutdowner, l, log)
	}
}))

// ServeExitCode is the exit code of the process when a server stops on its own.
const ServeExitCode = 1

// idleTimeout closes a connection that waits that long between two requests: a client let in for
// a while, as during a pairing, does not keep its connection forever. A stream, which no longer
// speaks HTTP, is not bound by it.
var idleTimeout = 2 * time.Minute

// Serve starts an HTTP server on the transport of l when the process starts and stops it when the
// process stops; every request reaches the handler of l with its Peer in its context. A server that
// fails while running shuts the process down with ServeExitCode: a service a client cannot reach
// must not keep running as if it were healthy.
func Serve(lc fx.Lifecycle, shutdowner fx.Shutdowner, l Listener, log zerolog.Logger) {
	log = log.With().Str("listener", l.Name).Logger()
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		l.Handler.ServeHTTP(w, r.WithContext(WithPeer(r.Context(), l.Transport.Peer(r))))
	})
	srv := &http.Server{
		Handler: handler, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: idleTimeout,
		ErrorLog: stdlog.New(serverLog{log: log}, "", 0),
		// OPTIONS * reaches the handler of the listener as any request does, which on the network
		// refuses it unsigned, rather than the answer net/http gives on its own.
		DisableGeneralOptionsHandler: true,
	}
	lc.Append(fx.Hook{
		OnStart: func(ctx context.Context) error {
			ln, err := l.Transport.Listen(ctx)
			if err != nil {
				return fmt.Errorf("listen on %s: %w", l.Transport.Address(), err)
			}
			log.Info().Str("address", l.Transport.Address()).Msg("listening")
			go func() {
				if err := srv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
					log.Error().Err(err).Msg("serve")
					if err := shutdowner.Shutdown(fx.ExitCode(ServeExitCode)); err != nil {
						log.Error().Err(err).Msg("shut down after the server failed")
					}
				}
			}()
			return nil
		},
		OnStop: func(ctx context.Context) error {
			if err := srv.Shutdown(ctx); err != nil {
				return fmt.Errorf("stop the server: %w", err)
			}
			return nil
		},
	})
}

// serverLog writes what an HTTP server reports to the logs of the service: a handshake that failed
// at debug, since anyone on the network can cause one, anything else, such as a panic of a
// handler, as an error.
type serverLog struct {
	log zerolog.Logger
}

func (l serverLog) Write(p []byte) (int, error) {
	text := strings.TrimSpace(string(p))
	event := l.log.Error()
	if strings.HasPrefix(text, "http: TLS handshake error") {
		event = l.log.Debug()
	}
	event.Str("report", text).Msg("the server reports")
	return len(p), nil
}
