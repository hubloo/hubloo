package claudecode

import (
	"fmt"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// progress is what the agent tells of a call that runs: how long it has run, in whole seconds.
func progress(toolUseID string, elapsed int, extra string) string {
	return fmt.Sprintf(
		`{"type":"tool_progress","tool_use_id":%q,"tool_name":"Bash","parent_tool_use_id":null,`+
			`"elapsed_time_seconds":%d%s,"uuid":"u","session_id":"s"}`, toolUseID, elapsed, extra)
}

// startOf is the start of the last version of the call among the updates, nil when it has none or
// the call did not go out.
func startOf(t *testing.T, updates []executor.Update) *time.Time {
	t.Helper()
	items := upserts(updates)
	require.NotEmpty(t, items, "the call goes out")
	call := items[len(items)-1].GetToolCall()
	if call.GetStartTime() == nil {
		return nil
	}
	start := call.GetStartTime().AsTime()
	return &start
}

func TestACallStartsWhenTheAgentCallsIt(t *testing.T) {
	tr, c := busy(t)

	called := tr.event(agentEvent(rmToolUse))

	assert.Equal(t, c.now(), *startOf(t, called))
}

func TestACallThatAsksTheUserStartsOnceAllowed(t *testing.T) {
	tr, c := busy(t)
	tr.event(agentEvent(rmToolUse))
	c.advance(2 * time.Second)

	asked := tr.event(permissionEvent("per_1", "toolu_P"))
	assert.Nil(t, startOf(t, asked), "no start while the user decides")

	c.advance(3 * time.Minute)
	allowed := tr.answered("per_1", true)
	assert.Equal(t, c.now(), *startOf(t, allowed))
}

func TestACallAskedForBeforeItComesHasNoStart(t *testing.T) {
	tr, _ := busy(t)
	tr.event(permissionEvent("per_1", "toolu_P"))

	called := tr.event(agentEvent(rmToolUse))

	assert.Nil(t, startOf(t, called))
}

func TestARefusedCallNeverStarts(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(rmToolUse))
	tr.event(permissionEvent("per_1", "toolu_P"))

	refusedCall := tr.answered("per_1", false)

	assert.Empty(t, upserts(refusedCall), "the call does not go out again with a start")
}

func TestTheAgentTellsWhenACallWaitingItsTurnStarted(t *testing.T) {
	tr, c := busy(t)
	tr.event(agentEvent(rmToolUse))
	c.advance(30 * time.Second)

	told := tr.event(agentEvent(progress("toolu_P", 10, "")))
	assert.Equal(t, c.now().Add(-10*time.Second), *startOf(t, told))

	// The next second says the same, in whole seconds: the call does not go out again.
	c.advance(1500 * time.Millisecond)
	assert.Empty(t, upserts(tr.event(agentEvent(progress("toolu_P", 11, "")))))
}

func TestWhatSaysNothingOfTheRunLeavesTheStart(t *testing.T) {
	tr, c := busy(t)
	tr.event(agentEvent(rmToolUse))
	c.advance(time.Minute)

	for _, line := range []string{
		progress("toolu_P", 0, ""),
		progress("toolu_P", 4, `,"subagent_type":"Explore"`),
		progress("toolu_unknown", 4, ""),
		progress("hook-PreToolUse-toolu_P-heartbeat-0", 4, ""),
	} {
		assert.Empty(t, upserts(tr.event(agentEvent(line))), line)
	}

	tr.event(permissionEvent("per_1", "toolu_P"))
	assert.Empty(t, upserts(tr.event(agentEvent(progress("toolu_P", 4, "")))), "the call waits for the user")
}

func TestADoneCallKeepsItsStart(t *testing.T) {
	tr, c := busy(t)
	tr.event(agentEvent(rmToolUse))
	started := c.now()
	c.advance(time.Minute)
	tr.event(agentEvent(rmToolResult))

	assert.Empty(t, upserts(tr.event(agentEvent(progress("toolu_P", 4, "")))))
	tr.startAt("toolu_P", nil)
	assert.Empty(t, upserts(tr.flush()))
	assert.Equal(t, started, tr.tools["toolu_P"].GetToolCall().GetStartTime().AsTime())
	assert.NotEqual(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING, tr.tools["toolu_P"].GetToolCall().GetStatus())
}
