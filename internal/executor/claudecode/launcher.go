package claudecode

import (
	"context"

	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	"github.com/hubloo/hubloo/internal/runner"
)

// runnerLauncher launches the runners of the executor with the supervisor of the service.
type runnerLauncher struct {
	launcher runner.Launcher
}

// NewRunnerLauncher returns the Launcher that starts the runners with launcher, the supervisor of
// the runner processes.
func NewRunnerLauncher(launcher runner.Launcher) Launcher {
	return &runnerLauncher{launcher: launcher}
}

func (l *runnerLauncher) Launch(ctx context.Context, start *runnerv1.Start) (Process, error) {
	return l.launcher.Launch(ctx, start) //nolint:wrapcheck // the executor says what failed
}
