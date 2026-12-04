// Package module computes the blocks of information the inspector shows about a session. Each
// block computes a declarative view on the service; the app renders it with the components of the
// design system, so a block never needs code in the app.
package module

import (
	"context"
	"errors"
	"slices"
	"time"

	"go.uber.org/fx"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Module provides the Registry of the blocks and the Runner that computes them.
var Module = fx.Module("module", fx.Provide(NewRegistry, NewRunner))

// The domain errors of the modules.
var (
	// ErrModuleNotFound is a module the registry does not hold, or not active for the session.
	ErrModuleNotFound = errors.New("MODULE_NOT_FOUND")
	// ErrActionNotFound is an action the module does not offer.
	ErrActionNotFound = errors.New("ACTION_NOT_FOUND")
	// ErrDuplicateModule is two blocks registered under the same identifier.
	ErrDuplicateModule = errors.New("DUPLICATE_MODULE")
)

// Capability names what a block needs from a connector or an executor of the session.
type Capability string

// The capabilities the built-in blocks rely on.
const (
	// CapabilityContext is the executor reporting the context window and the duration.
	CapabilityContext Capability = "context"
	// CapabilityLimits is the executor reporting the limits of the subscription.
	CapabilityLimits Capability = "limits"
	// CapabilityAgents is the executor reporting its sub-agents.
	CapabilityAgents Capability = "agents"
	// CapabilityTasks is the executor reporting the tasks of the agent.
	CapabilityTasks Capability = "tasks"
	// CapabilityBackgroundTasks is the executor reporting the tasks the agent runs in the
	// background.
	CapabilityBackgroundTasks Capability = "background_tasks"
	// CapabilityGit is a git repository in the folder of the session.
	CapabilityGit Capability = "git"
	// CapabilityPullRequests is a connector knowing the pull requests of the repository.
	CapabilityPullRequests Capability = "pull_requests"
	// CapabilityChecks is a connector knowing the checks of the branch.
	CapabilityChecks Capability = "checks"
	// CapabilityWorksite is the session working in a worksite of a provider, such as an
	// environment of Colony.
	CapabilityWorksite Capability = "worksite"
)

// Block is a block of information about a session: what the glossary calls a module. It is not
// named Module only because the Fx module of this package already is.
type Block interface {
	// ID identifies the block, stable across versions, such as git.
	ID() string
	// Order places the block in the inspector, the smallest first.
	Order() int32
	// Requires lists the capabilities the session must offer for the block to be active.
	Requires() []Capability
	// Compute returns the view of the block for the session, nil when it has nothing to show.
	Compute(ctx context.Context, in Input) (*hubloov1.View, error)
}

// Actor is a block that offers actions, the buttons of its view.
type Actor interface {
	// Action runs the action of the block for the session; ErrActionNotFound when it offers none
	// of that identifier.
	Action(ctx context.Context, in Input, actionID string) error
}

// Input is what a block reads about one session. A source is nil when the session cannot provide
// it; Capabilities says which ones it can.
type Input struct {
	SessionID string
	// Now is the time the views are computed at, for the ages and the durations.
	Now          time.Time
	Capabilities []Capability
	// Unknown are the capabilities whose source has said nothing yet since the service started,
	// such as the context of a session whose agent has not run since: a block that needs one is
	// left as the app holds it, neither computed nor removed.
	Unknown         []Capability
	Usage           UsageReader
	Limits          LimitReader
	Agents          AgentReader
	Tasks           TaskReader
	BackgroundTasks BackgroundTaskReader
	Git             GitReader
	PullRequests    PullRequestReader
	Checks          CheckReader
	Worksite        WorksiteSource
}

// Has tells whether the session offers every one of the capabilities.
func (in Input) Has(capabilities ...Capability) bool {
	for _, c := range capabilities {
		if !slices.Contains(in.Capabilities, c) {
			return false
		}
	}
	return true
}

// Knows tells whether every one of the capabilities has a source that has spoken: false when one
// of them is Unknown.
func (in Input) Knows(capabilities ...Capability) bool {
	for _, c := range capabilities {
		if slices.Contains(in.Unknown, c) {
			return false
		}
	}
	return true
}

// AsBlock annotates the constructor of a block so Fx adds it to the registry.
func AsBlock(constructor any) any {
	return fx.Annotate(constructor, fx.As(new(Block)), fx.ResultTags(`group:"blocks"`))
}
