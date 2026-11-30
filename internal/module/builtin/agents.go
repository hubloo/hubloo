package builtin

import (
	"context"
	"fmt"
	"slices"

	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/view"
)

type agentsBlock struct{}

// NewAgents returns the block of the sub-agents, shown only while one of them runs: those done
// stay beside the running ones until the last finishes.
func NewAgents() module.Block {
	return agentsBlock{}
}

func (agentsBlock) ID() string   { return "agents" }
func (agentsBlock) Order() int32 { return orderAgents }
func (agentsBlock) Requires() []module.Capability {
	return []module.Capability{module.CapabilityAgents}
}

var agentStatuses = map[module.AgentStatus]hubloov1.StatusKind{
	module.AgentRunning:   hubloov1.StatusKind_STATUS_KIND_RUNNING,
	module.AgentSucceeded: hubloov1.StatusKind_STATUS_KIND_SUCCEEDED,
	module.AgentFailed:    hubloov1.StatusKind_STATUS_KIND_FAILED,
}

func (agentsBlock) Compute(ctx context.Context, in module.Input) (*hubloov1.View, error) {
	if in.Agents == nil {
		return nil, nil
	}
	agents, err := in.Agents.Agents(ctx, in.SessionID)
	if err != nil {
		return nil, fmt.Errorf("read the agents: %w", err)
	}
	running := slices.ContainsFunc(agents, func(a module.Agent) bool { return a.Status == module.AgentRunning })
	if !running {
		return nil, nil
	}
	rows := make([]*hubloov1.View, 0, len(agents))
	for _, a := range agents {
		if a.Status == module.AgentUnknown {
			continue
		}
		row := &hubloov1.Row{
			Status:        agentStatuses[a.Status],
			Text:          a.Name,
			TrailingValue: duration(a.Duration),
		}
		if a.Status == module.AgentRunning && !a.Started.IsZero() {
			// The app keeps the time of a running sub-agent going between two views.
			row.TrailingSince = timestamppb.New(a.Started)
		}
		rows = append(rows, view.Row(row))
	}
	return view.Section("Agents", "", rows...), nil
}
