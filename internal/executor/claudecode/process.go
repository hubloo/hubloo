package claudecode

import (
	"context"

	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
)

// Launcher starts runner processes.
type Launcher interface {
	// Launch starts a runner and gives it start, its first command.
	Launch(ctx context.Context, start *runnerv1.Start) (Process, error)
}

// Process is a running runner.
type Process interface {
	// Send writes a command to the runner.
	Send(ctx context.Context, command *runnerv1.Command) error
	// Events is what the runner writes, closed once it has exited.
	Events() <-chan *runnerv1.Event
	// Stop ends the runner and waits until it has exited or ctx is done.
	Stop(ctx context.Context) error
	// Wait waits for the runner to exit and returns why: nil when it exited with status 0.
	Wait() error
}
