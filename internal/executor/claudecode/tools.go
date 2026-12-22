package claudecode

import (
	"context"
	"encoding/json"

	"github.com/hubloo/hubloo/internal/agenttools"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// agentToolNames returns the names under which the agents call the tools of registry, which act on
// the session or its task and never show in the conversation, and among them those whose calls wait
// for the user. They are those of every role: a session keeps its conversation when it stops being a
// chat of a task.
func agentToolNames(registry agenttools.Registry) (hidden, waiting map[string]bool) {
	hidden, waiting = map[string]bool{}, map[string]bool{}
	for role := range hubloov1.TaskRole_name {
		for _, tool := range registry.Tools(hubloov1.TaskRole(role)) {
			name := "mcp__" + AgentToolsServer + "__" + tool.Name()
			hidden[name] = true
			if w, ok := tool.(agenttools.Waiting); ok && w.WaitsForUser() {
				waiting[name] = true
			}
		}
	}
	return hidden, waiting
}

// toolCaller runs the tools of hubloo the agent of one session calls.
type toolCaller struct {
	registry  agenttools.Registry
	userID    string
	sessionID string
	taskID    string
	taskRole  hubloov1.TaskRole
}

// call runs the tool an invocation names and returns the command that answers it.
func (c toolCaller) call(ctx context.Context, inv *runnerv1.ToolInvocation) *runnerv1.Command {
	input := json.RawMessage(inv.GetInputJson())
	if len(input) == 0 {
		input = json.RawMessage("{}")
	}
	res, err := c.registry.Call(ctx, inv.GetName(), agenttools.Invocation{
		UserID: c.userID, SessionID: c.sessionID, TaskID: c.taskID, TaskRole: c.taskRole, Input: input,
	})
	return &runnerv1.Command{Command: &runnerv1.Command_ToolResult{
		ToolResult: agenttools.ToolResult(inv.GetInvocationId(), res, err),
	}}
}
