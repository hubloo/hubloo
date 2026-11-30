package inspector

import (
	"context"
	"encoding/json"
	"time"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
)

// agentTools are the tools through which the agent starts a sub-agent.
var agentTools = map[string]bool{"Agent": true, "Task": true}

// shellTool is the tool through which the agent runs a shell command.
const shellTool = "Bash"

// reported is what the agent of a session reported, for the modules. The service keeps it in
// memory only: after a restart, a block whose source has said nothing yet is left as the app holds
// it, and the context and the time worked are read back from the conversation once the app shows
// the session.
type reported struct {
	usage executor.Usage
	// worked is how long the agent worked, the sum of its turns.
	worked time.Duration
	limits []executor.Limit
	tasks  []executor.Task
	// usageKnown, limitsKnown and tasksKnown tell that the usage, the limits and the tasks were
	// reported, or read back, since the service started; restoring tells that the usage is being
	// read back.
	usageKnown, limitsKnown, tasksKnown, restoring bool
	// subAgents are the sub-agents of the current batch, in the order they started.
	subAgents []*subAgent
	// finished holds the tool calls of the turn seen finished, so that each is observed once.
	finished map[string]bool
}

// subAgent is a sub-agent the agent started.
type subAgent struct {
	toolUseID string
	name      string
	status    module.AgentStatus
	started   time.Time
	// ended is when it finished; zero while it runs.
	ended time.Time
}

func newReported() reported {
	return reported{finished: map[string]bool{}}
}

// unknown are the capabilities of the reports the modules cannot read yet.
func (r *reported) unknown() []module.Capability {
	var unknown []module.Capability
	if !r.usageKnown {
		unknown = append(unknown, module.CapabilityContext)
	}
	if !r.limitsKnown {
		unknown = append(unknown, module.CapabilityLimits)
	}
	if !r.tasksKnown {
		unknown = append(unknown, module.CapabilityTasks)
	}
	return unknown
}

// agents returns the sub-agents as the modules read them at now.
func (r *reported) agents(now time.Time) []module.Agent {
	out := make([]module.Agent, 0, len(r.subAgents))
	for _, a := range r.subAgents {
		end := a.ended
		if end.IsZero() {
			end = now
		}
		out = append(out, module.Agent{
			Name: a.name, Status: a.status, Started: a.started, Duration: max(end.Sub(a.started), 0),
		})
	}
	return out
}

// effects are what an update asks of the git state and of the pull request, once the lock of the
// session is released.
type effects struct {
	// command is a shell command the agent ran, for the tracker to observe.
	command string
	// pokeGit reads the git state again.
	pokeGit bool
}

func (i *inspector) Apply(ctx context.Context, _, sessionID string, update executor.Update) {
	f := i.session(sessionID)
	if f == nil {
		return
	}
	if moved, ok := update.(executor.CwdChanged); ok {
		if err := i.move(ctx, f, moved.Cwd); err != nil {
			f.log.Warn().Err(err).Msg("follow the folder the agent moved to")
		}
		return
	}
	now := i.now()
	f.mu.Lock()
	changed, todo := f.apply(update, now)
	archive := f.archiveDue && !f.working
	if archive {
		f.archiveDue = false
	}
	f.mu.Unlock()
	i.observe(f.userID, sessionID, todo)
	if archive {
		i.mergedTo(f)
	}
	if changed {
		i.refresh(ctx, f, nil)
	}
}

// apply records an update; it reports whether the modules may show something else, and what to
// ask of the git state and the pull request. The caller holds the lock of the session.
func (f *followed) apply(update executor.Update, now time.Time) (bool, effects) {
	switch u := update.(type) {
	case executor.Usage:
		f.usage, f.usageKnown = u, true
		return true, effects{}
	case executor.Limits:
		f.limits, f.limitsKnown = u.Limits, true
		return true, effects{}
	case executor.Tasks:
		f.tasks, f.tasksKnown = u.Tasks, true
		return true, effects{}
	case executor.ItemUpserted:
		return f.item(u.Item, now)
	case executor.StateChanged:
		// An agent that waits for the answer to a question is still in its turn.
		f.working = u.State == hubloov1.SessionState_SESSION_STATE_WORKING ||
			(u.State == hubloov1.SessionState_SESSION_STATE_WAITING && f.asking > 0)
		return false, effects{}
	case executor.PermissionPending:
		f.asking++
		return false, effects{}
	case executor.PermissionResolved:
		f.asking = max(f.asking-1, 0)
		return false, effects{}
	case executor.Exited:
		f.working, f.asking = false, 0
		return false, effects{}
	case executor.TurnEnded:
		// The turn may have changed anything in the folder; its tool calls are all finished.
		f.working, f.asking = false, 0
		f.finished = map[string]bool{}
		return false, effects{pokeGit: true}
	default:
		return false, effects{}
	}
}

// item records an item of the conversation: the duration of a turn, a sub-agent, or a tool call
// that may have changed the folder.
func (f *followed) item(it *hubloov1.Item, now time.Time) (bool, effects) {
	if it.GetAgentId() != "" {
		return false, effects{}
	}
	if ended := it.GetTurnEnded(); ended != nil {
		f.worked += time.Duration(ended.GetDurationMs()) * time.Millisecond
		return true, effects{}
	}
	call := it.GetToolCall()
	if call == nil || call.GetToolUseId() == "" {
		return false, effects{}
	}
	if agentTools[call.GetName()] {
		return f.subAgent(call, it.GetCreateTime().AsTime(), now), effects{}
	}
	if !finished(call.GetStatus()) || f.finished[call.GetToolUseId()] {
		return false, effects{}
	}
	f.finished[call.GetToolUseId()] = true
	switch {
	case call.GetName() == shellTool:
		var input struct {
			Command string `json:"command"`
		}
		if json.Unmarshal([]byte(call.GetInputJson()), &input) == nil && input.Command != "" {
			return false, effects{command: input.Command}
		}
		return false, effects{pokeGit: true}
	case call.GetFilePath() != "":
		return false, effects{pokeGit: true}
	default:
		return false, effects{}
	}
}

// subAgent records where a sub-agent stands. The sub-agents of a batch stay together until the
// last one finishes: the first one started after that begins a new batch.
func (f *followed) subAgent(call *hubloov1.ToolCall, started, now time.Time) bool {
	var a *subAgent
	for _, known := range f.subAgents {
		if known.toolUseID == call.GetToolUseId() {
			a = known
		}
	}
	if a == nil {
		if !f.agentRunning() {
			f.subAgents = nil
		}
		if started.Unix() <= 0 {
			started = now
		}
		a = &subAgent{toolUseID: call.GetToolUseId(), name: agentName(call.GetInputJson()), started: started}
		f.subAgents = append(f.subAgents, a)
	}
	status := agentStatus(call.GetStatus())
	if a.status == status {
		return false
	}
	a.status = status
	if status != module.AgentRunning && a.ended.IsZero() {
		a.ended = now
	}
	return true
}

func (f *followed) agentRunning() bool {
	for _, a := range f.subAgents {
		if a.status == module.AgentRunning {
			return true
		}
	}
	return false
}

// agentName is what the agent said the sub-agent does, else its kind.
func agentName(inputJSON string) string {
	var input struct {
		Description  string `json:"description"`
		SubagentType string `json:"subagent_type"`
	}
	_ = json.Unmarshal([]byte(inputJSON), &input)
	switch {
	case input.Description != "":
		return input.Description
	case input.SubagentType != "":
		return input.SubagentType
	default:
		return "Agent"
	}
}

func agentStatus(status hubloov1.ToolCallStatus) module.AgentStatus {
	switch status {
	case hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING:
		return module.AgentRunning
	case hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED:
		return module.AgentSucceeded
	case hubloov1.ToolCallStatus_TOOL_CALL_STATUS_FAILED, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_REFUSED:
		return module.AgentFailed
	case hubloov1.ToolCallStatus_TOOL_CALL_STATUS_UNSPECIFIED:
		return module.AgentUnknown
	default:
		return module.AgentUnknown
	}
}

// finished tells whether a tool call has run, successfully or not.
func finished(status hubloov1.ToolCallStatus) bool {
	return status == hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED ||
		status == hubloov1.ToolCallStatus_TOOL_CALL_STATUS_FAILED
}

// observe asks the tracker to read the git state of a session again after what its agent did,
// and the poller to read its pull request again after a command that may have changed it.
func (i *inspector) observe(userID, sessionID string, todo effects) {
	if todo.command != "" {
		reaction := i.tracker.Observe(userID, sessionID, todo.command)
		todo.pokeGit = !reaction.Git
		if target, ok := i.target(sessionID); ok && reaction.PullRequest {
			i.poller.Poke(target)
		}
	}
	if todo.pokeGit {
		i.tracker.Poke(userID, sessionID)
	}
}
