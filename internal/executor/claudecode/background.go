package claudecode

import (
	"cmp"
	"encoding/json"
	"slices"

	"github.com/hubloo/hubloo/internal/executor"
)

// backgroundKinds are the kinds of the tasks Claude Code runs in the background that the inspector
// shows as such: commands and monitors, MCP tasks and workflows. Its sub-agents belong to the block
// of the agents, and its housekeeping, such as saving its memory, to nobody.
var backgroundKinds = map[string]bool{
	"local_bash":     true,
	"monitor_mcp":    true,
	"monitor_ws":     true,
	"mcp_task":       true,
	"local_workflow": true,
}

// backgroundEnds are the ends of a task as task_updated and task_notification say them.
var backgroundEnds = map[string]executor.BackgroundStatus{
	"completed": executor.BackgroundSucceeded,
	"failed":    executor.BackgroundFailed,
	"killed":    executor.BackgroundStopped,
	"stopped":   executor.BackgroundStopped,
}

// sdkTaskMessage holds what the messages of the SDK about the tasks of the agent say: task_started,
// task_updated, task_notification and background_tasks_changed.
type sdkTaskMessage struct {
	TaskID         string `json:"task_id"`
	TaskType       string `json:"task_type"`
	ToolUseID      string `json:"tool_use_id"`
	Description    string `json:"description"`
	IsBackgrounded *bool  `json:"is_backgrounded"`
	Ambient        bool   `json:"ambient"`
	SkipTranscript bool   `json:"skip_transcript"`
	// Status is how the task ended, in task_notification.
	Status string       `json:"status"`
	Patch  sdkTaskPatch `json:"patch"`
	// Tasks are those running in the background, in background_tasks_changed.
	Tasks []sdkTask `json:"tasks"`
}

// sdkTask is a task of the agent as background_tasks_changed lists it.
type sdkTask struct {
	TaskID      string `json:"task_id"`
	TaskType    string `json:"task_type"`
	Description string `json:"description"`
	Ambient     bool   `json:"ambient"`
}

// sdkTaskPatch is what changed in a task, in task_updated.
type sdkTaskPatch struct {
	Status         string `json:"status"`
	IsBackgrounded *bool  `json:"is_backgrounded"`
}

// backgroundTask is a task of the agent as the translator follows it, from the first message that
// names it: Claude Code says it started, went to the background and ended in task_started,
// task_updated and task_notification, and lists those running in the background in
// background_tasks_changed, a list that catches a task whose start or end went unsaid.
type backgroundTask struct {
	id string
	// shown tells whether the task is of a kind the inspector shows.
	shown bool
	// backgrounded tells that the task runs in the background, not for a call that waits for it.
	backgrounded bool
	toolUseID    string
	description  string
	// status is BackgroundRunning until the task ends.
	status executor.BackgroundStatus
	// sent is what was last reported of the task.
	sent executor.BackgroundTask
}

// taskMessage follows a message of the SDK about the tasks of the agent; one it cannot read
// changes nothing.
func (t *translator) taskMessage(subtype string, raw []byte) {
	var m sdkTaskMessage
	if json.Unmarshal(raw, &m) != nil {
		return
	}
	switch subtype {
	case "task_started":
		t.taskStarted(&m)
	case "task_updated":
		t.taskUpdated(&m)
	case "task_notification":
		t.taskNotified(&m)
	case "background_tasks_changed":
		t.backgroundChanged(m.Tasks)
	}
}

// taskStarted follows a task that starts. A task that ended and starts again, as a workflow the
// agent resumes, runs again.
func (t *translator) taskStarted(m *sdkTaskMessage) {
	b := t.backgroundTask(m.TaskID)
	if b == nil {
		return
	}
	b.shown = backgroundKinds[m.TaskType] && !m.Ambient && !m.SkipTranscript
	b.description = cmp.Or(m.Description, b.description)
	b.toolUseID = cmp.Or(m.ToolUseID, b.toolUseID)
	// Only the tasks a call may wait for say whether they run in the background.
	b.backgrounded = b.backgrounded || m.IsBackgrounded == nil || *m.IsBackgrounded
	b.status = executor.BackgroundRunning
	t.reportBackground(b)
}

// taskUpdated follows a task that goes to the background, or ends.
func (t *translator) taskUpdated(m *sdkTaskMessage) {
	b := t.background[m.TaskID]
	if b == nil {
		return
	}
	if m.Patch.IsBackgrounded != nil && *m.Patch.IsBackgrounded {
		b.backgrounded = true
	}
	t.taskEnded(b, m.Patch.Status)
	t.reportBackground(b)
}

// taskNotified follows a task that ended.
func (t *translator) taskNotified(m *sdkTaskMessage) {
	if b := t.background[m.TaskID]; b != nil {
		t.taskEnded(b, m.Status)
		t.reportBackground(b)
	}
}

// taskEnded records how a task ended, when status says it ended: the first word of how it ended
// stands.
func (t *translator) taskEnded(b *backgroundTask, status string) {
	end, ok := backgroundEnds[status]
	if ok && (b.status == executor.BackgroundRunning || b.status == executor.BackgroundUnknown) {
		b.status = end
	}
}

// backgroundChanged follows the list of the tasks running in the background: a task it lists runs
// there, unless it was seen ending, since the list may name a task that has just ended; a task it
// leaves out has ended, how unknown until a later message says it.
func (t *translator) backgroundChanged(live []sdkTask) {
	listed := make(map[string]bool, len(live))
	for _, l := range live {
		b := t.backgroundTask(l.TaskID)
		if b == nil {
			continue
		}
		listed[l.TaskID] = true
		if b.status == executor.BackgroundUnknown && !b.backgrounded {
			// First named by the list, before its task_started.
			b.status = executor.BackgroundRunning
			b.shown = backgroundKinds[l.TaskType] && !l.Ambient
		}
		b.backgrounded = true
		b.description = cmp.Or(b.description, l.Description)
		t.reportBackground(b)
	}
	for _, id := range t.backgroundIDs() {
		b := t.background[id]
		if b.backgrounded && b.status == executor.BackgroundRunning && !listed[id] {
			b.status = executor.BackgroundUnknown
			t.reportBackground(b)
		}
	}
}

// endBackground ends the tasks still running in the background when the agent that runs them
// stops: Claude Code stops them as it exits.
func (t *translator) endBackground() {
	for _, id := range t.backgroundIDs() {
		b := t.background[id]
		if b.status == executor.BackgroundRunning {
			b.status = executor.BackgroundStopped
			t.reportBackground(b)
		}
	}
	clear(t.background)
}

// backgroundTask returns the task of id, followed from now on when it is new; nil without an id.
func (t *translator) backgroundTask(id string) *backgroundTask {
	if id == "" {
		return nil
	}
	b := t.background[id]
	if b == nil {
		b = &backgroundTask{id: id}
		t.background[id] = b
	}
	return b
}

// backgroundIDs returns the identifiers of the tasks followed, sorted so that what they report
// comes in the same order every time.
func (t *translator) backgroundIDs() []string {
	ids := make([]string, 0, len(t.background))
	for id := range t.background {
		ids = append(ids, id)
	}
	slices.Sort(ids)
	return ids
}

// reportBackground reports where a task shown in the background stands, when it changed. A task
// that ended unseen, such as a command the agent waited for, is forgotten: Claude Code follows
// every command as a task.
func (t *translator) reportBackground(b *backgroundTask) {
	if !b.shown || !b.backgrounded {
		if b.status != executor.BackgroundRunning {
			delete(t.background, b.id)
		}
		return
	}
	command, shell := t.backgroundCommand(b)
	task := executor.BackgroundTask{ID: b.id, Command: command, Shell: shell, Status: b.status}
	if task == b.sent {
		return
	}
	b.sent = task
	t.out = append(t.out, task)
}

// backgroundCommand returns the command line a task runs, read from the input of the call that
// started it, or else what the agent said of the task.
func (t *translator) backgroundCommand(b *backgroundTask) (string, bool) {
	var input struct {
		Command string `json:"command"`
	}
	if call := t.tools[b.toolUseID].GetToolCall(); call != nil &&
		json.Unmarshal([]byte(call.GetInputJson()), &input) == nil && input.Command != "" {
		return input.Command, true
	}
	return b.description, false
}
