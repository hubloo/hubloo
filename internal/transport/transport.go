// Package transport serves the API on the transport clients reach the service through.
package transport

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"
)

// Transport opens the listener clients reach the service through: a Unix socket today, a network
// address later.
type Transport interface {
	// Listen opens the listener.
	Listen(ctx context.Context) (net.Listener, error)
	// Address names where the service listens, for the logs.
	Address() string
}

// Module serves the API handler on the provided Transport for the life of the process.
var Module = fx.Module("transport", fx.Invoke(Serve))

// Serve starts an HTTP server on the transport when the process starts and stops it when the
// process stops.
func Serve(lc fx.Lifecycle, t Transport, handler http.Handler, log zerolog.Logger) {
	srv := &http.Server{Handler: handler, ReadHeaderTimeout: 10 * time.Second}
	lc.Append(fx.Hook{
		OnStart: func(ctx context.Context) error {
			ln, err := t.Listen(ctx)
			if err != nil {
				return fmt.Errorf("listen on %s: %w", t.Address(), err)
			}
			log.Info().Str("address", t.Address()).Msg("listening")
			go func() {
				if err := srv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
					log.Error().Err(err).Msg("serve")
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
