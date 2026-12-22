// Package app assembles the modules of the hubloo service into a process.
package app

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/rs/zerolog"
	"github.com/spf13/cobra"
	"go.uber.org/fx"
	"go.uber.org/fx/fxevent"
	"golang.org/x/sys/unix"

	"github.com/hubloo/hubloo/internal/admin"
	"github.com/hubloo/hubloo/internal/agenttools"
	agenttoolsbuiltin "github.com/hubloo/hubloo/internal/agenttools/builtin"
	"github.com/hubloo/hubloo/internal/api"
	"github.com/hubloo/hubloo/internal/bus/memory"
	"github.com/hubloo/hubloo/internal/card"
	cardannotation "github.com/hubloo/hubloo/internal/card/annotation"
	cardchart "github.com/hubloo/hubloo/internal/card/chart"
	cardchoice "github.com/hubloo/hubloo/internal/card/choice"
	cardcodetour "github.com/hubloo/hubloo/internal/card/codetour"
	cardcompare "github.com/hubloo/hubloo/internal/card/compare"
	carddeck "github.com/hubloo/hubloo/internal/card/deck"
	carddiagram "github.com/hubloo/hubloo/internal/card/diagram"
	carddiff "github.com/hubloo/hubloo/internal/card/diff"
	cardfilepreview "github.com/hubloo/hubloo/internal/card/filepreview"
	cardform "github.com/hubloo/hubloo/internal/card/form"
	cardimage "github.com/hubloo/hubloo/internal/card/image"
	cardmetrics "github.com/hubloo/hubloo/internal/card/metrics"
	cardopen "github.com/hubloo/hubloo/internal/card/open"
	cardrecording "github.com/hubloo/hubloo/internal/card/recording"
	cardsqlite "github.com/hubloo/hubloo/internal/card/sqlite"
	cardsummary "github.com/hubloo/hubloo/internal/card/summary"
	cardtable "github.com/hubloo/hubloo/internal/card/table"
	cardtimeline "github.com/hubloo/hubloo/internal/card/timeline"
	cardview "github.com/hubloo/hubloo/internal/card/view"
	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/connector"
	"github.com/hubloo/hubloo/internal/connector/github"
	"github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/datadir"
	directoryosfs "github.com/hubloo/hubloo/internal/directory/osfs"
	"github.com/hubloo/hubloo/internal/event"
	eventsqlite "github.com/hubloo/hubloo/internal/event/sqlite"
	"github.com/hubloo/hubloo/internal/executor"
	"github.com/hubloo/hubloo/internal/executor/claudecode"
	"github.com/hubloo/hubloo/internal/history"
	historyclaudecode "github.com/hubloo/hubloo/internal/history/claudecode"
	historysqlite "github.com/hubloo/hubloo/internal/history/sqlite"
	"github.com/hubloo/hubloo/internal/history/storesink"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/identity/local"
	"github.com/hubloo/hubloo/internal/identity/signed"
	"github.com/hubloo/hubloo/internal/importer"
	importersqlite "github.com/hubloo/hubloo/internal/importer/sqlite"
	"github.com/hubloo/hubloo/internal/inspector"
	inspectorsqlite "github.com/hubloo/hubloo/internal/inspector/sqlite"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	keystorefile "github.com/hubloo/hubloo/internal/keystore/file"
	"github.com/hubloo/hubloo/internal/machine"
	menusqlite "github.com/hubloo/hubloo/internal/menu/sqlite"
	"github.com/hubloo/hubloo/internal/module"
	modulebuiltin "github.com/hubloo/hubloo/internal/module/builtin"
	pairingmemory "github.com/hubloo/hubloo/internal/pairing/memory"
	"github.com/hubloo/hubloo/internal/profiling"
	"github.com/hubloo/hubloo/internal/project"
	projectsqlite "github.com/hubloo/hubloo/internal/project/sqlite"
	"github.com/hubloo/hubloo/internal/remember"
	"github.com/hubloo/hubloo/internal/runner"
	searchsqlite "github.com/hubloo/hubloo/internal/search/sqlite"
	serverkeyfile "github.com/hubloo/hubloo/internal/serverkey/file"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/sessionservice"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
	"github.com/hubloo/hubloo/internal/stream"
	taskosfs "github.com/hubloo/hubloo/internal/task/osfs"
	"github.com/hubloo/hubloo/internal/taskrun/runtools"
	"github.com/hubloo/hubloo/internal/taskrunservice"
	"github.com/hubloo/hubloo/internal/taskservice"
	"github.com/hubloo/hubloo/internal/taskservice/tasktools"
	"github.com/hubloo/hubloo/internal/tool"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/transport/unixsocket"
	"github.com/hubloo/hubloo/internal/user"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/internal/userenv"
	"github.com/hubloo/hubloo/internal/worksite"
	worksitecolony "github.com/hubloo/hubloo/internal/worksite/colony"
	worksitefolder "github.com/hubloo/hubloo/internal/worksite/folder"
	"github.com/hubloo/hubloo/internal/workspace/fsnotify"
	"github.com/hubloo/hubloo/internal/workspace/gitcli"
	"github.com/hubloo/hubloo/pkg/kit/logger"
	"github.com/hubloo/hubloo/pkg/kit/system"
	"github.com/hubloo/hubloo/pkg/version"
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
		serverkeyfile.Module,
		sqlite.Module,
		usersqlite.Module,
		sessionsqlite.Module,
		itemsqlite.Module,
		eventsqlite.Module,
		storesqlite.Module,
		searchsqlite.Module,
		projectsqlite.Module,
		menusqlite.Module,
		card.Module,
		cardsqlite.Module,
		taskosfs.Module,
		taskservice.Module,
		tasktools.Module,
		machine.Module,
		agenttools.Module,
		agenttoolsbuiltin.Module,
		cardannotation.Module,
		cardchart.Module,
		cardchoice.Module,
		cardcodetour.Module,
		cardcompare.Module,
		carddeck.Module,
		carddiagram.Module,
		carddiff.Module,
		cardfilepreview.Module,
		cardform.Module,
		cardimage.Module,
		cardmetrics.Module,
		cardopen.Module,
		cardrecording.Module,
		cardsummary.Module,
		cardtable.Module,
		cardtimeline.Module,
		cardview.Module,
		executor.Module,
		claudecode.Module,
		module.Module,
		modulebuiltin.Module,
		sessionservice.Module,
		// The sessions and the tasks know each other through what each declares.
		fx.Provide(func(links taskservice.Links) sessionservice.Tasks { return links }),
		fx.Provide(func(sessions sessionservice.SessionService) taskservice.Chats { return sessions }),
		taskrunservice.Module,
		fx.Decorate(taskrunservice.ForUser),
		runtools.Module,
		connector.Module,
		github.Module,
		fx.Provide(system.New),
		userenv.Module,
		runner.Module,
		compat.Module,
		fx.Provide(DefaultUser),
		local.Module,
		memory.Module,
		fx.Provide(func(events event.EventLog) stream.EventSource { return events }),
		fx.Provide(stream.NewStoreStateSource),
		streams,
		historyclaudecode.Module,
		historysqlite.Module,
		storesink.Module,
		history.Module,
		importersqlite.Module,
		importer.Module,
		directoryosfs.Module,
		api.Module,
		admin.Module,
		pairingmemory.Module,
		signed.Module,
		unixsocket.Module,
		listeners(cfg),
		transport.Module,
		gitcli.Module,
		fsnotify.Module,
		tool.Module,
		worksite.Module,
		worksitefolder.Module,
		worksitecolony.Module,
		remember.Module,
		project.Module,
		inspectorsqlite.Module,
		inspector.Module,
		profiling.Module,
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
	if err := app.Start(startCtx); errors.Is(err, datadir.ErrServiceRunning) {
		// The chain of the modules that could not be built says nothing to whoever ran serve twice.
		return fmt.Errorf("another hubloo service is running (%w)", datadir.ErrServiceRunning)
	} else if err != nil {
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

// ServeCommand is `hubloo serve`: it runs the service until interrupted, logging to logs, or to the
// file --log-file names. launchd expands nothing in the paths of a LaunchAgent, so the flag takes a
// leading ~/ for the home directory. When logs is a file, the stderr of the process, the log file
// takes its place, so that a panic lands there too.
func ServeCommand(logs io.Writer) *cobra.Command {
	var logFile string
	cmd := &cobra.Command{
		Use:   "serve",
		Short: "Run the hubloo service",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			if logFile != "" {
				file, err := openLogFile(logFile)
				if err != nil {
					return err
				}
				defer func() { _ = file.Close() }()
				if stderr, ok := logs.(*os.File); ok {
					if err := unix.Dup2(int(file.Fd()), int(stderr.Fd())); err != nil {
						return fmt.Errorf("send stderr to the log file: %w", err)
					}
				} else {
					logs = file
				}
			}
			cfg, err := config.Load()
			if err != nil {
				return err //nolint:wrapcheck // already says what failed
			}
			log, err := logger.New(logs, cfg.LogLevel, cfg.LogPretty)
			if err != nil {
				return err //nolint:wrapcheck // already says what failed
			}
			// The first line of a new process: what follows in a shared log is its own, as hubloo
			// install and update read it.
			log.Info().Str("version", version.Version).Msg("starting")
			return Run(cmd.Context(), cfg, log)
		},
	}
	cmd.Flags().StringVar(&logFile, "log-file", "", "append the logs to this file (~/ is the home directory)")
	return cmd
}

// MaxLogSize is the size past which the log file is moved to <file>.1 when the service starts.
const MaxLogSize = 10 << 20

// openLogFile opens path for appending, creating it and its directory readable by this account only.
// A file past MaxLogSize is moved to path.1 first, replacing the one before.
func openLogFile(path string) (*os.File, error) {
	if rest, ok := strings.CutPrefix(path, "~/"); ok {
		home, err := os.UserHomeDir()
		if err != nil {
			return nil, fmt.Errorf("find the home directory: %w", err)
		}
		path = filepath.Join(home, rest)
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, fmt.Errorf("create the directory of the log file: %w", err)
	}
	if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() && info.Size() > MaxLogSize {
		if err := os.Rename(path, path+".1"); err != nil {
			return nil, fmt.Errorf("rotate the log file: %w", err)
		}
	}
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600) //nolint:gosec // the path is the flag of the user
	if err != nil {
		return nil, fmt.Errorf("open the log file: %w", err)
	}
	// The mode of OpenFile applies only to a file it creates.
	if err := file.Chmod(0o600); err != nil {
		_ = file.Close()
		return nil, fmt.Errorf("restrict the log file: %w", err)
	}
	return file, nil
}
