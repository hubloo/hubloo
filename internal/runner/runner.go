// Package runner finds the runner executable and runs one runner process per agent session,
// talking to it in length-prefixed protobuf frames on its stdin and its stdout.
package runner

import (
	"context"
	"errors"

	"go.uber.org/fx"
)

// Module provides the Locator of the runner.
var Module = fx.Module("runner", fx.Provide(NewLocator))

var (
	// ErrNotFound is returned when no runner executable can be found.
	ErrNotFound = errors.New("RUNNER_NOT_FOUND")
	// ErrVersionUnreadable is returned when the runner does not print its versions as expected.
	ErrVersionUnreadable = errors.New("RUNNER_VERSION_UNREADABLE")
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
