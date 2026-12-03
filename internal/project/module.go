package project

import (
	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/workspace"
)

// Module provides the Tracker, closed when the process stops, and the FolderInspector.
var Module = fx.Module("project", fx.Provide(NewFolderInspector), fx.Provide(func(
	lc fx.Lifecycle, repo workspace.GitRepository, watcher workspace.Watcher, projects ProjectRepository, log zerolog.Logger,
) Tracker {
	t := NewTracker(repo, watcher, projects, log)
	lc.Append(fx.StopHook(t.Close))
	return t
}))
