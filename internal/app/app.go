// Package app assembles the modules of the hubloo service into a process.
package app

import (
	"context"
	"errors"
	"fmt"
	"io"

	"github.com/rs/zerolog"
	"github.com/spf13/cobra"
	"go.uber.org/fx"
	"go.uber.org/fx/fxevent"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/api"
	"github.com/hubloo/hubloo/internal/bus/memory"
	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/connector"
	"github.com/hubloo/hubloo/internal/connector/github"
	"github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/datadir"
	"github.com/hubloo/hubloo/internal/event"
	eventsqlite "github.com/hubloo/hubloo/internal/event/sqlite"
	"github.com/hubloo/hubloo/internal/history/claudecode"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/identity/local"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	keystorefile "github.com/hubloo/hubloo/internal/keystore/file"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/runner"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
	"github.com/hubloo/hubloo/internal/stream"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/transport/unixsocket"
	"github.com/hubloo/hubloo/internal/user"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/internal/workspace/fsnotify"
	"github.com/hubloo/hubloo/internal/workspace/gitcli"
	"github.com/hubloo/hubloo/pkg/kit/logger"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// ErrServiceFailed is returned by Run when a module shut the service down because it failed.
var ErrServiceFailed = errors.New("SERVICE_FAILED")

// Modules are the modules of the service, wired around the configuration and the logger.
func Modules(cfg config.Config, log zerolog.Logger) fx.Option {
	return fx.Options(
		fx.Supply(cfg, log),
		fx.WithLogger(func() fxevent.Logger { return fxevent.NopLogger }),
		datadir.Module,
		keystorefile.Module,
		sqlite.Module,
		usersqlite.Module,
		sessionsqlite.Module,
		itemsqlite.Module,
		eventsqlite.Module,
		storesqlite.Module,
		machine.Module,
		agenttools.Module,
		connector.Module,
		github.Module,
		fx.Provide(system.New),
		runner.Module,
		compat.Module,
		fx.Provide(DefaultUser),
		local.Module,
		memory.Module,
		fx.Provide(func(events event.EventLog) stream.EventSource { return events }),
		stream.Module,
		claudecode.Module,
		api.Module,
		unixsocket.Module,
		transport.Module,
		gitcli.Module,
		fsnotify.Module,
	)
}

// DefaultUser is the user a local machine serves: the default user of its users, created on the
// first connection.
func DefaultUser(users user.UserRepository) identity.DefaultUserID {
	return func(ctx context.Context) (string, error) {
		got, err := users.EnsureDefault(ctx)
		if err != nil {
			return "", fmt.Errorf("ensure the default user: %w", err)
		}
		return got.ID, nil
	}
}

// Run starts the service, keeps it running until ctx is done or a module shuts it down, then stops
// it. A shutdown with a non-zero exit code is returned as an error. The options are added to the
// modules, for a test to decorate one of them.
func Run(ctx context.Context, cfg config.Config, log zerolog.Logger, opts ...fx.Option) error {
	app := fx.New(Modules(cfg, log), fx.Options(opts...))
	startCtx, cancelStart := context.WithTimeout(context.WithoutCancel(ctx), app.StartTimeout())
	defer cancelStart()
	if err := app.Start(startCtx); err != nil {
		return fmt.Errorf("start the service: %w", err)
	}
	var signal fx.ShutdownSignal
	select {
	case <-ctx.Done():
	case signal = <-app.Wait():
	}
	stopCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), app.StopTimeout())
	defer cancel()
	if err := app.Stop(stopCtx); err != nil {
		return fmt.Errorf("stop the service: %w", err)
	}
	if signal.ExitCode != 0 {
		return fmt.Errorf("the service stopped with exit code %d: %w", signal.ExitCode, ErrServiceFailed)
	}
	log.Info().Msg("stopped")
	return nil
}

// ServeCommand is `hubloo serve`: it runs the service until interrupted, logging to logs.
func ServeCommand(logs io.Writer) *cobra.Command {
	return &cobra.Command{
		Use:   "serve",
		Short: "Run the hubloo service",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			cfg, err := config.Load()
			if err != nil {
				return err //nolint:wrapcheck // already says what failed
			}
			log, err := logger.New(logs, cfg.LogLevel, cfg.LogPretty)
			if err != nil {
				return err //nolint:wrapcheck // already says what failed
			}
			return Run(cmd.Context(), cfg, log)
		},
	}
}
