// Package runner finds the runner executable and runs one runner process per agent session,
// talking to it in length-prefixed protobuf frames on its stdin and its stdout.
package runner

import (
	"context"
	"errors"

	"go.uber.org/fx"

	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
)

// Module provides the Locator and the Launcher of the runner.
var Module = fx.Module("runner", fx.Provide(NewLocator, NewLauncher))

var (
	// ErrNotFound is returned when no runner executable can be found.
	ErrNotFound = errors.New("RUNNER_NOT_FOUND")
	// ErrVersionUnreadable is returned when the runner does not print its versions as expected.
	ErrVersionUnreadable = errors.New("RUNNER_VERSION_UNREADABLE")
	// ErrExited is returned when a command is sent to a runner that has exited.
	ErrExited = errors.New("RUNNER_EXITED")
	// ErrProtocol is returned when the runner writes something that is not a frame of an event.
	ErrProtocol = errors.New("RUNNER_PROTOCOL")
)

// Info is what the runner executable says about itself.
type Info struct {
	// Path is the runner executable.
	Path string
	// Version is the version of the runner.
	Version string
	// ClaudeCodeVersion is the version of Claude Code the runner was built and tested with.
	ClaudeCodeVersion string
}

// Locator finds the runner executable.
type Locator interface {
	// Locate returns the path of the runner executable, or ErrNotFound.
	Locate(ctx context.Context) (string, error)
	// Inspect locates the runner and reads its versions.
	Inspect(ctx context.Context) (Info, error)
}

// Launcher starts runner processes.
type Launcher interface {
	// Launch starts a runner and gives it start as its first command. ctx bounds the life of the
	// process: once it is done, the runner and its children are killed.
	Launch(ctx context.Context, start *runnerv1.Start) (Process, error)
}

// Process is a running runner.
type Process interface {
	// Send writes a command to the runner.
	Send(ctx context.Context, cmd *runnerv1.Command) error
	// Events delivers the events of the runner, and is closed once the runner has closed its
	// stdout. The caller drains it: the runner blocks while its events are not read.
	Events() <-chan *runnerv1.Event
	// Stop asks the runner to stop, waits for it to exit, and kills it with its children when it
	// has not exited after a grace period or once ctx is done.
	Stop(ctx context.Context) error
	// Wait waits for the runner to exit and its events to be delivered, and returns why it exited.
	Wait() error
	// Done is closed once the runner has exited and its events have been delivered.
	Done() <-chan struct{}
}
