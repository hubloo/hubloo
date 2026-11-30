package doctor

import (
	"cmp"
	"context"
	"sync"
	"time"

	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/runner"
	"github.com/hubloo/hubloo/pkg/kit/cli"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// versionTimeout bounds the lookups of `hubloo version`, which answers at once: a hung executable
// shows as absent.
const versionTimeout = 3 * time.Second

// absent is the version of what cannot be found or read.
const absent = "absent"

// Versions returns the versions of the runner and of the claude this machine runs sessions with,
// "absent" for one that cannot be found or read. They are read side by side, since each runs an
// executable.
func Versions(ctx context.Context, checker compat.Checker, runners runner.Locator) []cli.Component {
	ctx, cancel := context.WithTimeout(ctx, versionTimeout)
	defer cancel()
	var (
		info      runner.Info
		runnerErr error
		report    compat.Report
		wg        sync.WaitGroup
	)
	wg.Go(func() { info, runnerErr = runners.Inspect(ctx) })
	// A report that failed after reading the version of claude, such as for a missing runner,
	// still holds it.
	wg.Go(func() { report, _ = checker.Check(ctx) })
	wg.Wait()
	runnerVersion := absent
	if runnerErr == nil {
		runnerVersion = info.Version
	}
	return []cli.Component{
		{Name: "runner", Version: runnerVersion},
		{Name: "claude", Version: cmp.Or(report.ClaudeVersion, absent)},
	}
}

// Components returns the Versions of the runner and the claude of the configuration, for the
// version command of the program.
func Components(ctx context.Context) ([]cli.Component, error) {
	cfg, err := config.Load()
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	sys := system.New()
	return ComponentsOn(ctx, sys, runner.NewLocator(cfg, sys)), nil
}

// ComponentsOn returns the Versions of the runners finds and of the claude found on sys.
func ComponentsOn(ctx context.Context, sys system.System, runners runner.Locator) []cli.Component {
	return Versions(ctx, compat.NewChecker(sys, runners), runners)
}
