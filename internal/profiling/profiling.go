// Package profiling serves the profiles of the Go runtime of the service (net/http/pprof) to its
// developers, on a transport only the owner of the service reaches, when the configuration asks
// for it. Off, it opens nothing.
package profiling

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/pprof" //nolint:gosec // served on its own handler, behind a switch for developers
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/transport/unixsocket"
)

// Module serves the profiles on the Unix socket of the configuration when its Pprof switch is on.
var Module = fx.Module("profiling", fx.Invoke(func(lc fx.Lifecycle, cfg config.Config, log zerolog.Logger) {
	if cfg.Pprof {
		Serve(lc, unixsocket.New(cfg.PprofSocketPath()), log)
	}
}))

// Serve serves Handler on the transport from the start of the process to its stop. A transport
// that cannot listen fails the start, as the developer asked for the profiles; a server that fails
// once serving is logged and leaves the service running, since it serves no client.
func Serve(lc fx.Lifecycle, t transport.Transport, log zerolog.Logger) {
	srv := &http.Server{Handler: Handler(), ReadHeaderTimeout: 10 * time.Second}
	lc.Append(fx.Hook{
		OnStart: func(ctx context.Context) error {
			ln, err := t.Listen(ctx)
			if err != nil {
				return fmt.Errorf("listen for the profiles on %s: %w", t.Address(), err)
			}
			log.Warn().Str("address", t.Address()).Msg("serving the profiles, a switch for developers")
			go func() {
				if err := srv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
					log.Error().Err(err).Msg("serve the profiles")
				}
			}()
			return nil
		},
		OnStop: func(ctx context.Context) error {
			if err := srv.Shutdown(ctx); err != nil {
				return fmt.Errorf("stop serving the profiles: %w", err)
			}
			return nil
		},
	})
}

// Handler serves the profiles under /debug/pprof/, as `go tool pprof` reads them.
func Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/debug/pprof/", pprof.Index)
	mux.HandleFunc("/debug/pprof/cmdline", pprof.Cmdline)
	mux.HandleFunc("/debug/pprof/profile", pprof.Profile)
	mux.HandleFunc("/debug/pprof/symbol", pprof.Symbol)
	mux.HandleFunc("/debug/pprof/trace", pprof.Trace)
	return mux
}
