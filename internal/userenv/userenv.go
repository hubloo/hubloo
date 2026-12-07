// Package userenv gives the agents the environment of the user, as a terminal has it. launchd
// starts the service with a handful of variables and a PATH of the system folders alone, where
// the tools the user installed are missing: the environment comes from the login shell of the
// user instead, run once as editors run it, and again when an agent starts long after.
package userenv

import (
	"context"
	"errors"
	"slices"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	kitconfig "github.com/hubloo/hubloo/pkg/kit/config"
)

// Module provides the Environment, resolved from the start of the service.
var Module = fx.Module("userenv", fx.Provide(NewEnvironment))

const (
	// DefaultTimeout bounds a run of the login shell: past it, the shell and what it started are
	// killed.
	DefaultTimeout = 5 * time.Second
	// DefaultMaxAge is how long an environment serves the agents before the next one to start
	// resolves it again, for a tool installed meanwhile.
	DefaultMaxAge = 5 * time.Minute
	// DefaultStaleWait is how long an agent waits for an environment past its age to be resolved
	// again before it starts with the one it has.
	DefaultStaleWait = time.Second
)

var (
	// ErrNoShell is returned when the user record names no login shell.
	ErrNoShell = errors.New("LOGIN_SHELL_UNKNOWN")
	// ErrShellTimeout is returned when the login shell did not print its environment in time.
	ErrShellTimeout = errors.New("LOGIN_SHELL_TIMEOUT")
	// ErrNoEnvironment is returned when the login shell exited without printing its environment.
	ErrNoEnvironment = errors.New("LOGIN_SHELL_NO_ENVIRONMENT")
)

// Environment is the environment the agents run with.
type Environment interface {
	// Environ returns the environment of the user as KEY=value entries, never empty. Before the
	// first resolution ends, it waits for it while ctx lets it, then falls back to the
	// environment of the service with the usual folders of tools first in PATH.
	Environ(ctx context.Context) []string
	// EnvironNow returns at once the environment of the user known now: the last one resolved,
	// whatever its age, else the fallback of Environ. It never waits for the login shell, nor runs
	// it: what must not wait for it, as the start of a session asking a tool, takes this one.
	EnvironNow() []string
}

// Options tune the Environment; a zero field takes its default.
type Options struct {
	// Service is the environment of the service; nil takes the one of the process.
	Service []string
	// Timeout bounds a run of the login shell.
	Timeout time.Duration
	// MaxAge is how long an environment serves before it is resolved again.
	MaxAge time.Duration
	// StaleWait is how long an agent waits for an environment past MaxAge to be resolved again.
	StaleWait time.Duration
	// ToolDirs are the folders the fallback puts first in PATH, a leading ~/ for the home
	// directory; those that do not exist are left out.
	ToolDirs []string
}

// defaultToolDirs are where the installers of the usual tools put them, in the order a terminal
// configured by them looks: Homebrew, then the folders of the user.
var defaultToolDirs = []string{
	"~/.local/bin", "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "~/go/bin",
}

func (o Options) withDefaults() Options {
	if o.Service == nil {
		o.Service = kitconfig.Environ()
	}
	if o.Timeout <= 0 {
		o.Timeout = DefaultTimeout
	}
	if o.MaxAge <= 0 {
		o.MaxAge = DefaultMaxAge
	}
	if o.StaleWait <= 0 {
		o.StaleWait = DefaultStaleWait
	}
	if o.ToolDirs == nil {
		o.ToolDirs = defaultToolDirs
	}
	return o
}

type loginShell struct {
	shell string
	home  string
	opts  Options
	log   zerolog.Logger

	// lifetime is done once the service stops, which kills a shell still running.
	lifetime context.Context
	cancel   context.CancelFunc
	wg       sync.WaitGroup

	// mu guards what follows.
	mu sync.Mutex
	// env is nil until the first resolution ends.
	env        []string
	resolvedAt time.Time
	// resolving is closed when the resolution in flight ends; nil when none is.
	resolving chan struct{}
	stopped   bool
}

// NewEnvironment returns the Environment of the login shell the configuration names, resolved
// from the start of the service and killed with it.
func NewEnvironment(lc fx.Lifecycle, cfg config.Config, log zerolog.Logger) Environment {
	return NewEnvironmentWithOptions(lc, cfg, log, Options{})
}

// NewEnvironmentWithOptions is NewEnvironment tuned by opts.
func NewEnvironmentWithOptions(lc fx.Lifecycle, cfg config.Config, log zerolog.Logger, opts Options) Environment {
	lifetime, cancel := context.WithCancel(context.Background())
	s := &loginShell{
		shell: cfg.UserShell, home: cfg.HomeDir, opts: opts.withDefaults(), log: log,
		lifetime: lifetime, cancel: cancel,
	}
	lc.Append(fx.Hook{
		OnStart: func(context.Context) error {
			if s.shell == "" {
				s.log.Warn().Msg("the user record names no login shell: the agents run with the environment of the service")
			}
			s.mu.Lock()
			s.resolveLocked()
			s.mu.Unlock()
			return nil
		},
		OnStop: func(context.Context) error {
			s.mu.Lock()
			s.stopped = true
			s.mu.Unlock()
			s.cancel()
			s.wg.Wait()
			return nil
		},
	})
	return s
}

func (s *loginShell) Environ(ctx context.Context) []string {
	s.mu.Lock()
	current := s.env
	if current != nil && time.Since(s.resolvedAt) < s.opts.MaxAge {
		s.mu.Unlock()
		return current
	}
	done := s.resolveLocked()
	s.mu.Unlock()
	// An environment past its age still serves an agent the shell keeps waiting; none yet is
	// worth the whole wait, which the timeout of the shell bounds.
	var stale <-chan time.Time
	if current != nil {
		timer := time.NewTimer(s.opts.StaleWait)
		defer timer.Stop()
		stale = timer.C
	}
	select {
	case <-done:
	case <-stale:
	case <-ctx.Done():
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.env == nil {
		return s.fallback()
	}
	return s.env
}

func (s *loginShell) EnvironNow() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.env == nil {
		return s.fallback()
	}
	return s.env
}

// resolveLocked starts a resolution unless one is in flight, and returns a channel closed once it
// ends. s.mu is held.
func (s *loginShell) resolveLocked() <-chan struct{} {
	if s.resolving != nil {
		return s.resolving
	}
	done := make(chan struct{})
	if s.stopped {
		close(done)
		return done
	}
	s.resolving = done
	s.wg.Go(func() {
		env := s.resolve()
		s.mu.Lock()
		switch {
		case env != nil:
			s.env = env
		case s.env == nil:
			s.env = s.fallback()
		}
		// A failure keeps the last environment until the next agent past MaxAge, so that a shell
		// that hangs costs one wait per MaxAge, not one per agent.
		s.resolvedAt = time.Now()
		s.resolving = nil
		s.mu.Unlock()
		close(done)
	})
	return done
}

// resolve runs the login shell and returns the environment of the agents, or nil when it fails.
func (s *loginShell) resolve() []string {
	if s.shell == "" {
		return nil
	}
	started := time.Now()
	printed, err := run(s.lifetime, s.shell, s.home, s.opts.Service, s.opts.Timeout)
	if err != nil {
		if s.lifetime.Err() == nil {
			// The error says what failed, never what the shell printed.
			s.log.Warn().Err(err).Str("shell", s.shell).
				Msg("resolve the environment of the login shell: the agents keep the last one, else the environment of the service")
		}
		return nil
	}
	env := merge(s.opts.Service, printed)
	s.log.Info().Str("shell", s.shell).Int("variables", len(env)).Dur("took", time.Since(started)).
		Msg("resolved the environment of the login shell")
	return env
}

// fallback is the environment of the service, the folders of ToolDirs first in PATH.
func (s *loginShell) fallback() []string {
	return slices.Clip(withToolDirs(merge(s.opts.Service, nil), s.home, s.opts.ToolDirs))
}
