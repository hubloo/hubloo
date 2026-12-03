package claudecode

import (
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

const devServer = "npm run dev -- --port 3000\n# until stopped"

func TestTheBackgroundTasksFollowWhatClaudeCodeSaysOfThem(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "background.jsonl")

	assert.Equal(t, []executor.BackgroundTask{
		// The list names the command before its task_started says which call started it.
		{ID: "bash_1", Command: "Start the dev server", Status: executor.BackgroundRunning},
		{ID: "bash_1", Command: devServer, Shell: true, Status: executor.BackgroundRunning},
		// The tests ran in the foreground until they went to the background.
		{ID: "bash_2", Command: "go test ./...", Shell: true, Status: executor.BackgroundRunning},
		{ID: "bash_2", Command: "go test ./...", Shell: true, Status: executor.BackgroundFailed},
		{ID: "bash_1", Command: devServer, Shell: true, Status: executor.BackgroundStopped},
	}, ofType[executor.BackgroundTask](updates))
}

func TestReadingTheOutputOfABackgroundTaskLeavesItRunning(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(taskUse("toolu_bg", "Bash", `{"command":"make watch","run_in_background":true}`)))
	tr.event(agentEvent(started("bash_1", "toolu_bg", "local_bash", `"is_backgrounded":true`)))

	updates := tr.event(agentEvent(taskUse("toolu_out", "TaskOutput", `{"task_id":"bash_1","block":false}`)))
	updates = append(updates, tr.event(agentEvent(taskResultOf("toolu_out", `{"task":{"status":"running"}}`, false)))...)
	updates = append(updates, tr.event(agentEvent(
		`{"type":"system","subtype":"task_progress","task_id":"bash_1","description":"Watch","usage":{"duration_ms":1}}`,
	))...)

	assert.Empty(t, ofType[executor.BackgroundTask](updates))
}

func TestACommandTheAgentWaitedForIsForgottenOnceItEnds(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(started("bash_1", "", "local_bash", `"is_backgrounded":false`)))
	tr.event(agentEvent(started("agent_1", "", "local_agent", "")))
	require.Len(t, tr.background, 2)

	tr.event(agentEvent(`{"type":"system","subtype":"task_notification","task_id":"bash_1","status":"completed"}`))
	tr.event(agentEvent(`{"type":"system","subtype":"task_updated","task_id":"agent_1","patch":{"status":"completed"}}`))

	assert.Empty(t, tr.background)
}

func TestABackgroundTaskEndsAsClaudeCodeSays(t *testing.T) {
	ends := map[string]executor.BackgroundStatus{
		`"subtype":"task_notification","status":"completed"`:      executor.BackgroundSucceeded,
		`"subtype":"task_notification","status":"failed"`:         executor.BackgroundFailed,
		`"subtype":"task_notification","status":"stopped"`:        executor.BackgroundStopped,
		`"subtype":"task_updated","patch":{"status":"completed"}`: executor.BackgroundSucceeded,
		`"subtype":"task_updated","patch":{"status":"killed"}`:    executor.BackgroundStopped,
	}
	for end, want := range ends {
		t.Run(end, func(t *testing.T) {
			tr, _ := busy(t)
			tr.event(agentEvent(started("bash_1", "", "local_bash", `"description":"Watch"`)))

			updates := tr.event(agentEvent(`{"type":"system",` + end + `,"task_id":"bash_1"}`))

			assert.Equal(t, []executor.BackgroundTask{{ID: "bash_1", Command: "Watch", Status: want}},
				ofType[executor.BackgroundTask](updates))
		})
	}
}

func TestTheFirstWordOfHowABackgroundTaskEndedStands(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(started("bash_1", "", "local_bash", `"description":"Watch"`)))
	tr.event(agentEvent(`{"type":"system","subtype":"task_updated","task_id":"bash_1","patch":{"status":"failed"}}`))

	updates := tr.event(agentEvent(`{"type":"system","subtype":"task_notification","task_id":"bash_1","status":"completed"}`))
	updates = append(updates, tr.event(agentEvent(
		`{"type":"system","subtype":"task_updated","task_id":"bash_1","patch":{"status":"running"}}`,
	))...)

	assert.Empty(t, ofType[executor.BackgroundTask](updates))
}

func TestATaskTheListLeavesOutHasEndedUntilClaudeCodeSaysHow(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(started("bash_1", "", "local_bash", `"description":"Watch"`)))

	left := tr.event(agentEvent(listed()))
	again := tr.event(agentEvent(listed(`{"task_id":"bash_1","task_type":"local_bash","description":"Watch"}`)))
	told := tr.event(agentEvent(`{"type":"system","subtype":"task_notification","task_id":"bash_1","status":"completed"}`))

	assert.Equal(t, []executor.BackgroundTask{{ID: "bash_1", Command: "Watch", Status: executor.BackgroundUnknown}},
		ofType[executor.BackgroundTask](left))
	assert.Empty(t, ofType[executor.BackgroundTask](again), "a list late after the end does not run the task again")
	assert.Equal(t, []executor.BackgroundTask{{ID: "bash_1", Command: "Watch", Status: executor.BackgroundSucceeded}},
		ofType[executor.BackgroundTask](told))
}

func TestABackgroundTaskThatStartsAgainRunsAgain(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(started("flow_1", "", "local_workflow", `"description":"Spec"`)))
	tr.event(agentEvent(`{"type":"system","subtype":"task_notification","task_id":"flow_1","status":"stopped"}`))

	updates := tr.event(agentEvent(started("flow_1", "", "local_workflow", "")))

	assert.Equal(t, []executor.BackgroundTask{{ID: "flow_1", Command: "Spec", Status: executor.BackgroundRunning}},
		ofType[executor.BackgroundTask](updates))
}

func TestTheBackgroundTasksOfEveryKindButAgentsAndHousekeepingShow(t *testing.T) {
	kinds := map[string]bool{
		"local_bash": true, "monitor_mcp": true, "monitor_ws": true, "mcp_task": true, "local_workflow": true,
		"local_agent": false, "in_process_teammate": false, "remote_agent": false, "dream": false,
		"post_turn_memory": false, "auto_mode_scan": false,
	}
	for kind, shown := range kinds {
		t.Run(kind, func(t *testing.T) {
			tr, _ := busy(t)

			updates := tr.event(agentEvent(started("task_1", "", kind, `"description":"Watch the deploy"`)))

			if shown {
				assert.Len(t, ofType[executor.BackgroundTask](updates), 1)
			} else {
				assert.Empty(t, ofType[executor.BackgroundTask](updates))
			}
		})
	}
}

func TestANonCommandTaskSaysWhatTheAgentSaidOfIt(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(taskUse("toolu_mon", "Monitor", `{"description":"Watch the socket","ws":{"url":"wss://x"}}`)))

	updates := tr.event(agentEvent(started("mon_1", "toolu_mon", "monitor_ws", `"description":"Watch the socket"`)))

	assert.Equal(t, []executor.BackgroundTask{{ID: "mon_1", Command: "Watch the socket", Status: executor.BackgroundRunning}},
		ofType[executor.BackgroundTask](updates))
}

func TestWhatNamesNoTaskOrCannotBeReadChangesNothing(t *testing.T) {
	tr, _ := busy(t)
	messages := []string{
		`{"type":"system","subtype":"task_started","task_type":"local_bash","description":"No id"}`,
		`{"type":"system","subtype":"task_started","task_id":5}`,
		`{"type":"system","subtype":"task_updated","task_id":"nobody","patch":{"status":"completed"}}`,
		`{"type":"system","subtype":"task_notification","task_id":"nobody","status":"completed"}`,
		`{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_type":"local_bash"}]}`,
		`{"type":"system","subtype":"background_tasks_changed","tasks":"none"}`,
	}
	var updates []executor.Update
	for _, m := range messages {
		updates = append(updates, tr.event(agentEvent(m))...)
	}

	assert.Empty(t, ofType[executor.BackgroundTask](updates))
}

func TestTheBackgroundTasksStopWithTheAgent(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(started("bash_1", "", "local_bash", `"description":"Watch"`)))
	tr.event(agentEvent(started("bash_2", "", "local_bash", `"description":"Serve"`)))
	tr.event(agentEvent(`{"type":"system","subtype":"task_notification","task_id":"bash_2","status":"completed"}`))

	updates := tr.lost("the runner went away")

	require.IsType(t, executor.Exited{}, updates[len(updates)-1])
	assert.Equal(t, []executor.BackgroundTask{{ID: "bash_1", Command: "Watch", Status: executor.BackgroundStopped}},
		ofType[executor.BackgroundTask](updates))
}

// started is the task_started of a task of kind; more adds fields to it.
func started(id, toolUseID, kind, more string) string {
	message := `{"type":"system","subtype":"task_started","task_id":"` + id + `","task_type":"` + kind + `"`
	if toolUseID != "" {
		message += `,"tool_use_id":"` + toolUseID + `"`
	}
	if more != "" {
		message += "," + more
	}
	return message + "}"
}

// listed is the background_tasks_changed that lists tasks.
func listed(tasks ...string) string {
	return `{"type":"system","subtype":"background_tasks_changed","tasks":[` + strings.Join(tasks, ",") + "]}"
}

// launchResult is the result of a call of the Agent tool whose sub-agent goes on in the background.
const launchResult = `{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_agent",` +
	`"content":"Async agent launched successfully.\nagentId: agent_1"}]},"tool_use_result":{"status":"async_launched",` +
	`"isAsync":true,"agentId":"agent_1","description":"Review the routes","prompt":"Review them","outputFile":"/tmp/agent_1.output"}}`

// launchAgent has the agent start a sub-agent in the background.
func launchAgent(t *testing.T, tr *translator) {
	t.Helper()
	tr.event(agentEvent(taskUse("toolu_agent", "Agent", `{"description":"Review the routes","prompt":"Review them","run_in_background":true}`)))
	tr.event(agentEvent(started("agent_1", "toolu_agent", "local_agent", `"is_backgrounded":true`)))
	require.Len(t, upserts(tr.event(agentEvent(launchResult))), 1)
}

func TestABackgroundAgentRunsUntilItEnds(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(taskUse("toolu_agent", "Agent", `{"description":"Review the routes","prompt":"Review them","run_in_background":true}`)))
	tr.event(agentEvent(started("agent_1", "toolu_agent", "local_agent", `"is_backgrounded":true`)))

	launched := tr.event(agentEvent(launchResult))

	items := upserts(launched)
	require.Len(t, items, 1)
	assert.Equal(t, running, items[0].GetToolCall().GetStatus())
	assert.Contains(t, items[0].GetToolCall().GetOutput(), "agentId: agent_1", "the app names the agent from it")
	assert.Equal(t, []hubloov1.ActivityPhase{sending}, phases(launched), "the agent no longer waits for the call")
	turn := tr.event(agentEvent(`{"type":"result","subtype":"success","is_error":false}`))
	assert.Empty(t, toolCalls(turn), "the sub-agent outlives the turn")

	ended := upserts(tr.event(agentEvent(
		`{"type":"system","subtype":"task_notification","task_id":"agent_1","tool_use_id":"toolu_agent","status":"completed","summary":"Agent finished"}`,
	)))

	require.Len(t, ended, 1)
	assert.Equal(t, items[0].GetId(), ended[0].GetId())
	assert.Equal(t, succeeded, ended[0].GetToolCall().GetStatus())
	assert.Contains(t, ended[0].GetToolCall().GetOutput(), "agentId: agent_1")
}

func TestABackgroundAgentEndsAsClaudeCodeSays(t *testing.T) {
	ends := map[string]hubloov1.ToolCallStatus{
		`"subtype":"task_notification","status":"completed"`:      succeeded,
		`"subtype":"task_notification","status":"failed"`:         failed,
		`"subtype":"task_notification","status":"stopped"`:        failed,
		`"subtype":"task_updated","patch":{"status":"completed"}`: succeeded,
		`"subtype":"task_updated","patch":{"status":"killed"}`:    failed,
	}
	for end, want := range ends {
		t.Run(end, func(t *testing.T) {
			tr, _ := busy(t)
			launchAgent(t, tr)

			items := upserts(tr.event(agentEvent(`{"type":"system",` + end + `,"task_id":"agent_1"}`)))

			require.Len(t, items, 1)
			assert.Equal(t, want, items[0].GetToolCall().GetStatus())
		})
	}
}

func TestTheFirstWordOfHowABackgroundAgentEndedStands(t *testing.T) {
	tr, _ := busy(t)
	launchAgent(t, tr)
	tr.event(agentEvent(`{"type":"system","subtype":"task_updated","task_id":"agent_1","patch":{"status":"failed"}}`))

	late := tr.event(agentEvent(`{"type":"system","subtype":"task_notification","task_id":"agent_1","tool_use_id":"toolu_agent","status":"completed"}`))

	assert.Empty(t, upserts(late))
}

func TestABackgroundAgentTheAgentResumesRunsAgain(t *testing.T) {
	tr, _ := busy(t)
	launchAgent(t, tr)
	tr.event(agentEvent(`{"type":"system","subtype":"task_notification","task_id":"agent_1","tool_use_id":"toolu_agent","status":"completed"}`))

	// The agent resumes the sub-agent with a message: the task keeps the id of the agent, and names
	// the call that sent the message, or none.
	resumed := upserts(tr.event(agentEvent(started("agent_1", "toolu_send", "local_agent", `"is_backgrounded":true`))))
	ended := upserts(tr.event(agentEvent(`{"type":"system","subtype":"task_notification","task_id":"agent_1","tool_use_id":"toolu_send","status":"failed"}`)))

	require.Len(t, resumed, 1)
	assert.Equal(t, running, resumed[0].GetToolCall().GetStatus())
	require.Len(t, ended, 1)
	assert.Equal(t, failed, ended[0].GetToolCall().GetStatus())
}

func TestTheEndOfATaskLeavesTheCallsOfTheForegroundToTheirResult(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(taskUse("toolu_fg", "Agent", `{"description":"Review the routes","prompt":"Review them"}`)))
	tr.event(agentEvent(started("agent_1", "toolu_fg", "local_agent", `"is_backgrounded":false`)))
	tr.event(agentEvent(taskUse("toolu_sh", "Bash", `{"command":"go test ./..."}`)))
	tr.event(agentEvent(started("bash_1", "toolu_sh", "local_bash", `"is_backgrounded":false`)))

	updates := tr.event(agentEvent(`{"type":"system","subtype":"task_notification","task_id":"agent_1","tool_use_id":"toolu_fg","status":"completed"}`))
	updates = append(updates, tr.event(agentEvent(`{"type":"system","subtype":"task_notification","task_id":"bash_1","tool_use_id":"toolu_sh","status":"completed"}`))...)

	assert.Empty(t, upserts(updates), "their results say how they ended")
}

func TestABackgroundAgentStopsWithTheAgent(t *testing.T) {
	tr, _ := busy(t)
	launchAgent(t, tr)

	items := upserts(tr.lost("the runner went away"))

	require.Len(t, items, 1)
	assert.Equal(t, failed, items[0].GetToolCall().GetStatus())
}

func TestOnlyASubAgentLaunchedRunsUntilItsTaskEnds(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(taskUse("toolu_flow", "Workflow", `{"name":"spec"}`)))

	items := upserts(tr.event(agentEvent(`{"type":"user","message":{"role":"user","content":[{"type":"tool_result",` +
		`"tool_use_id":"toolu_flow","content":"Workflow launched."}]},"tool_use_result":{"status":"async_launched","agentId":"flow_1"}}`)))

	require.Len(t, items, 1)
	assert.Equal(t, succeeded, items[0].GetToolCall().GetStatus(), "the block of the background follows a workflow")
}

func TestASubAgentLaunchedByASubAgentRunsUntilItEnds(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"assistant","parent_tool_use_id":"toolu_parent","message":{"id":"m","content":[{"type":"tool_use",` +
		`"id":"toolu_child","name":"Agent","input":{"description":"Read the docs","prompt":"Read them","run_in_background":true}}]}}`))
	launched := upserts(tr.event(agentEvent(`{"type":"user","parent_tool_use_id":"toolu_parent","message":{"role":"user","content":[` +
		`{"type":"tool_result","tool_use_id":"toolu_child","content":"Async agent launched successfully.\nagentId: agent_2"}]},` +
		`"tool_use_result":{"status":"async_launched","agentId":"agent_2"}}`)))
	require.Len(t, launched, 1)
	assert.Equal(t, running, launched[0].GetToolCall().GetStatus())

	ended := upserts(tr.event(agentEvent(`{"type":"system","subtype":"task_notification","task_id":"agent_2","status":"completed"}`)))

	require.Len(t, ended, 1)
	assert.Equal(t, succeeded, ended[0].GetToolCall().GetStatus())
}

// toolCalls returns the tool calls among the items upserted.
func toolCalls(updates []executor.Update) []*hubloov1.ToolCall {
	var calls []*hubloov1.ToolCall
	for _, item := range upserts(updates) {
		if call := item.GetToolCall(); call != nil {
			calls = append(calls, call)
		}
	}
	return calls
}

func TestTheResultOfALaunchNamesItsAgent(t *testing.T) {
	assert.Equal(t, "a45a20496a42c0c07", agentOf("Async agent launched successfully. (Internal.)\nagentId: a45a20496a42c0c07 (internal ID)"))
	assert.Equal(t, "agent-1_b", agentOf("agentId: agent-1_b"))
	assert.Empty(t, agentOf("Done."))
}
