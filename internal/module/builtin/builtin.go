// Package builtin holds the blocks of the inspector compiled into the service: the context, the
// limits, the machine, the agents, what the agent runs in the background, the tasks, git, the
// worksite, the CI and the commits. Each is a pure function of what its sources answer, and shows nothing when there is
// nothing to show.
package builtin

import (
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/module"
)

// Module adds the built-in blocks to the registry.
var Module = fx.Module("builtin", fx.Provide(
	module.AsBlock(NewContext),
	module.AsBlock(NewLimits),
	module.AsBlock(NewMachine),
	module.AsBlock(NewAgents),
	module.AsBlock(NewBackground),
	module.AsBlock(NewTasks),
	module.AsBlock(NewGit),
	module.AsBlock(NewWorksite),
	module.AsBlock(NewCI),
	module.AsBlock(NewCommits),
))

// The places of the built-in blocks in the inspector, spaced so others can slip between them.
const (
	orderContext int32 = (iota + 1) * 10
	orderLimits
	orderAgents
	orderTasks
	orderGit
	orderCI
	orderCommits
)

// orderMachine sets the machine with the context and the limits, the blocks of what the session
// runs on, orderBackground what the agent runs in the background beside its sub-agents, and
// orderWorksite the worksite under the repository it is a worktree of.
const (
	orderMachine    = orderLimits + 5
	orderBackground = orderAgents + 5
	orderWorksite   = orderGit + 5
)

// moreLabel is the line that unfolds a list cut short.
const moreLabel = "voir plus"
