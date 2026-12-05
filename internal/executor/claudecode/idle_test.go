package claudecode

import (
	"fmt"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// idleCompactionAllowed is what the runner says of an agent whose settings keep compaction on.
func idleCompactionAllowed(minTokens int64) *runnerv1.Event {
	return &runnerv1.Event{Event: &runnerv1.Event_IdleCompaction{IdleCompaction: &runnerv1.IdleCompaction{
		Allowed: true, MinTokens: minTokens,
	}}}
}

// answer is a message the agent answered the user with, from a call that read and wrote tokens of
// context in all, written to the cache for 5m or 1h.
func answer(id string, tokens int64, ttl string) string {
	return fmt.Sprintf(`{"type":"assistant","message":{"id":%q,"model":"claude-opus-5-5",`+
		`"content":[{"type":"text","text":"Done."}],"usage":{"input_tokens":2,"cache_read_input_tokens":%d,`+
		`"cache_creation_input_tokens":1000,"output_tokens":98,"cache_creation":{"ephemeral_%s_input_tokens":1000}}},`+
		`"parent_tool_use_id":null,"uuid":"a-%s"}`, id, tokens-1100, ttl, id)
}

const doneResult = `{"type":"result","subtype":"success","is_error":false,"duration_ms":10,` +
	`"usage":{"input_tokens":2,"output_tokens":98},"user_message_uuids":["c1"]}`

// idleAgent returns a translator whose agent answered a message of the user and waits, its
// context filling tokens, its cache written for ttl, its settings allowing an idle compaction of a
// context of 200,000 tokens or more. The clock stands at the answer.
func idleAgent(t *testing.T, tokens int64, ttl string) (*translator, *clock) {
	t.Helper()
	tr, c := newTestTranslator()
	tr.started()
	tr.event(&runnerv1.Event{Event: &runnerv1.Event_Ready{Ready: &runnerv1.Ready{}}})
	tr.event(idleCompactionAllowed(200_000))
	_, ok := tr.userSent("c1", "c1", "Move the auth to a middleware.")
	require.True(t, ok)
	tr.event(agentEvent(answer("msg_1", tokens, ttl)))
	tr.event(agentEvent(doneResult))
	require.Equal(t, hubloov1.SessionState_SESSION_STATE_WAITING, tr.state)
	return tr, c
}

// lead is how long after the last call of the agent its conversation is compacted while idle.
const lead = 54 * time.Minute

func TestAnIdleAgentIsCompactedNineTenthsIntoTheHourOfItsCache(t *testing.T) {
	tr, c := idleAgent(t, 250_000, "1h")

	c.advance(lead - time.Second)
	assert.False(t, tr.idleCompactionDue(c.now()), "too early")
	c.advance(time.Second)
	assert.True(t, tr.idleCompactionDue(c.now()))
	c.advance(time.Second)
	assert.False(t, tr.idleCompactionDue(c.now()), "once per call")
}

func TestAClockLatePastTheTimeCompactsNothing(t *testing.T) {
	tr, c := idleAgent(t, 250_000, "1h")

	c.advance(lead + idleCompactionLate + time.Second)
	assert.False(t, tr.idleCompactionDue(c.now()), "the Mac slept: the cache may be gone")
	c.advance(time.Hour)
	assert.False(t, tr.idleCompactionDue(c.now()))
}

func TestOnlyALargeContextInAnHourCacheIsCompactedWhileIdle(t *testing.T) {
	short, c := idleAgent(t, 250_000, "5m")
	c.advance(4*time.Minute + 30*time.Second)
	assert.False(t, short.idleCompactionDue(c.now()), "a cache of five minutes")
	c.advance(lead)
	assert.False(t, short.idleCompactionDue(c.now()))

	small, c := idleAgent(t, 150_000, "1h")
	c.advance(lead)
	assert.False(t, small.idleCompactionDue(c.now()), "below the tokens of the settings")

	lowered, c := idleAgent(t, 150_000, "1h")
	lowered.event(idleCompactionAllowed(100_000))
	c.advance(lead)
	assert.True(t, lowered.idleCompactionDue(c.now()), "the settings ask for fewer tokens")
}

func TestACallThatWroteBothLivesFiveMinutes(t *testing.T) {
	tr, c := idleAgent(t, 250_000, "1h")
	tr.event(agentEvent(`{"type":"assistant","message":{"id":"msg_2","content":[],"usage":{"input_tokens":2,` +
		`"cache_read_input_tokens":240000,"cache_creation_input_tokens":2000,"output_tokens":10,` +
		`"cache_creation":{"ephemeral_1h_input_tokens":1000,"ephemeral_5m_input_tokens":1000}}},"uuid":"a2"}`))
	tr.event(agentEvent(doneResult))

	c.advance(lead)
	assert.False(t, tr.idleCompactionDue(c.now()))
}

func TestACallThatWritesNothingKeepsTheLifeOfTheCache(t *testing.T) {
	tr, c := idleAgent(t, 250_000, "1h")
	c.advance(10 * time.Minute)
	tr.event(agentEvent(`{"type":"assistant","message":{"id":"msg_2","content":[],"usage":{"input_tokens":2,` +
		`"cache_read_input_tokens":250000,"output_tokens":10}},"uuid":"a2"}`))
	tr.event(agentEvent(doneResult))

	c.advance(lead - time.Second)
	assert.False(t, tr.idleCompactionDue(c.now()), "the cache lives from the last call")
	c.advance(time.Second)
	assert.True(t, tr.idleCompactionDue(c.now()), "for the hour the call before asked")
}

func TestTheCacheLivesFromTheFirstWordOfTheAnswer(t *testing.T) {
	tr, c := idleAgent(t, 250_000, "1h")
	tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_2",` +
		`"usage":{"input_tokens":2,"cache_read_input_tokens":249000,"cache_creation_input_tokens":1000,"output_tokens":1,` +
		`"cache_creation":{"ephemeral_1h_input_tokens":1000}}}},"parent_tool_use_id":null,"uuid":"s1"}`))
	c.advance(3 * time.Minute)
	tr.event(agentEvent(answer("msg_2", 250_000, "1h")))
	tr.event(agentEvent(doneResult))

	c.advance(lead - 3*time.Minute)
	assert.True(t, tr.idleCompactionDue(c.now()))
}

func TestTheIdleCompactionWaitsForTheSettingsOfTheAgent(t *testing.T) {
	tr, c := newTestTranslator()
	tr.started()
	tr.event(&runnerv1.Event{Event: &runnerv1.Event_Ready{Ready: &runnerv1.Ready{}}})
	_, ok := tr.userSent("c1", "c1", "hello")
	require.True(t, ok)
	tr.event(agentEvent(answer("msg_1", 250_000, "1h")))
	tr.event(agentEvent(doneResult))
	c.advance(lead)
	assert.False(t, tr.idleCompactionDue(c.now()), "the runner said nothing")

	refused, c := idleAgent(t, 250_000, "1h")
	refused.event(&runnerv1.Event{Event: &runnerv1.Event_IdleCompaction{IdleCompaction: &runnerv1.IdleCompaction{
		MinTokens: 200_000,
	}}})
	c.advance(lead)
	assert.False(t, refused.idleCompactionDue(c.now()), "the settings turn it off")
}

func TestABusyAgentIsNotCompactedWhileIdle(t *testing.T) {
	working, c := idleAgent(t, 250_000, "1h")
	_, ok := working.userSent("c2", "c2", "And the tests?")
	require.True(t, ok)
	c.advance(lead)
	assert.False(t, working.idleCompactionDue(c.now()), "a turn runs")

	asking, c := idleAgent(t, 250_000, "1h")
	asking.event(&runnerv1.Event{Event: &runnerv1.Event_PermissionRequest{PermissionRequest: &runnerv1.PermissionRequest{
		RequestId: "per_1", ToolName: "Bash", InputJson: `{"command":"ls"}`,
	}}})
	c.advance(lead)
	assert.False(t, asking.idleCompactionDue(c.now()), "a question waits")

	stopping, c := idleAgent(t, 250_000, "1h")
	stopping.stop()
	c.advance(lead)
	assert.False(t, stopping.idleCompactionDue(c.now()), "the run stops")
}

func TestANearLimitIsNotSpentOnAnIdleCompaction(t *testing.T) {
	tr, c := idleAgent(t, 250_000, "1h")
	tr.event(agentEvent(fmt.Sprintf(`{"type":"rate_limit_event","rate_limit_info":`+
		`{"status":"allowed_warning","rateLimitType":"five_hour","utilization":0.92,"resetsAt":%d}}`,
		epoch.Add(3*time.Hour).Unix())))
	c.advance(lead)
	assert.False(t, tr.idleCompactionDue(c.now()))

	reset, c := idleAgent(t, 250_000, "1h")
	reset.event(agentEvent(fmt.Sprintf(`{"type":"rate_limit_event","rate_limit_info":`+
		`{"status":"allowed_warning","rateLimitType":"five_hour","utilization":0.92,"resetsAt":%d}}`,
		epoch.Add(30*time.Minute).Unix())))
	c.advance(lead)
	assert.True(t, reset.idleCompactionDue(c.now()), "the limit reset since")
}

// compactionLines is what the agent says through a compaction the service asked under key.
func compactionLines(key string) []string {
	return []string{
		`{"type":"command_lifecycle","command_uuid":"` + key + `","state":"started"}`,
		`{"type":"system","subtype":"status","status":"compacting"}`,
		`{"type":"system","subtype":"status","status":null,"compact_result":"success"}`,
		`{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"manual","pre_tokens":250000},"uuid":"b1","session_id":"s"}`,
		`{"type":"user","message":{"role":"user","content":` + jsonString(compactedSummaryMessage) + `},"parent_tool_use_id":null,"isSynthetic":true,"uuid":"u9","session_id":"s"}`,
		`{"type":"user","message":{"role":"user","content":"<local-command-stdout>Compacted </local-command-stdout>"},"parent_tool_use_id":null,"isReplay":true,"uuid":"u10","session_id":"s"}`,
		`{"type":"result","subtype":"success","is_error":false,"duration_ms":9000,"num_turns":0,"usage":{"input_tokens":0,"output_tokens":0},` +
			`"origin":{"kind":"unclassified"},"user_message_uuids":["` + key + `"]}`,
	}
}

func compactWhileIdle(t *testing.T, tr *translator, key string) []executor.Update {
	t.Helper()
	updates := tr.compactingWhileIdle(key)
	for _, line := range compactionLines(key) {
		updates = append(updates, tr.event(agentEvent(line))...)
	}
	return updates
}

func TestAnIdleCompactionRunsUnseen(t *testing.T) {
	tr, c := idleAgent(t, 250_000, "1h")
	c.advance(lead)
	require.True(t, tr.idleCompactionDue(c.now()))

	updates := compactWhileIdle(t, tr, "idle-1")

	assert.Empty(t, states(updates), "the session waits as it did")
	assert.Empty(t, ofType[executor.TurnEnded](updates))
	var notices []*hubloov1.Notice
	for _, item := range final(updates) {
		assert.Nil(t, item.GetTurnEnded(), "no end of a turn shows")
		assert.Nil(t, item.GetUserMessage(), "no message of the user shows")
		if notice := item.GetNotice(); notice != nil {
			notices = append(notices, notice)
		}
	}
	require.Len(t, notices, 1)
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_COMPACTED, notices[0].GetKind())
	assert.True(t, notices[0].GetIdle())
	assert.Equal(t, "1. Primary Request: fix the login.\n2. Done: the redirect keeps next.", notices[0].GetSummary())
	assert.False(t, tr.working)
	c.advance(time.Hour)
	assert.False(t, tr.idleCompactionDue(c.now()), "nothing left to keep warm")
}

func TestAMessageDuringAnIdleCompactionWaitsBehindIt(t *testing.T) {
	tr, c := idleAgent(t, 250_000, "1h")
	c.advance(lead)
	require.True(t, tr.idleCompactionDue(c.now()))
	started := tr.compactingWhileIdle("idle-1")

	sent, ok := tr.userSent("c2", "c2", "And the tests?")
	require.True(t, ok)
	var compaction []executor.Update
	for _, line := range compactionLines("idle-1") {
		compaction = append(compaction, tr.event(agentEvent(line))...)
	}
	taken := tr.event(agentEvent(`{"type":"command_lifecycle","command_uuid":"c2","state":"started"}`))

	assert.Empty(t, states(started))
	assert.Equal(t, []hubloov1.SessionState{hubloov1.SessionState_SESSION_STATE_WORKING}, states(sent),
		"the session shows the agent at work, the message waiting")
	assert.True(t, final(sent)[0].GetUserMessage().GetQueued())
	assert.Len(t, ofType[executor.TurnEnded](compaction), 1, "the compaction ends as a turn the user saw")
	for _, item := range final(compaction) {
		if notice := item.GetNotice(); notice != nil {
			assert.True(t, notice.GetIdle(), "made while the agent was idle all the same")
		}
	}
	assert.False(t, final(taken)[0].GetUserMessage().GetQueued(), "the message runs next")
}

func TestAnAgentCompactedSinceItsLastCallIsNotCompactedAgain(t *testing.T) {
	tr, c := idleAgent(t, 250_000, "1h")
	tr.event(agentEvent(`{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"auto","pre_tokens":250000}}`))
	c.advance(lead)
	assert.False(t, tr.idleCompactionDue(c.now()))

	_, ok := tr.userSent("c2", "c2", "Go on.")
	require.True(t, ok)
	tr.event(agentEvent(answer("msg_2", 250_000, "1h")))
	tr.event(agentEvent(`{"type":"result","subtype":"success","is_error":false,"usage":{},"user_message_uuids":["c2"]}`))
	c.advance(lead)
	assert.True(t, tr.idleCompactionDue(c.now()), "the next call fills the cache again")
}

const taskEnded = `{"type":"system","subtype":"task_notification","task_id":"bash_1","status":"completed"}`

func TestATaskEndingWhileTheAgentWaitsHasItsTurnFirst(t *testing.T) {
	tr, c := idleAgent(t, 250_000, "1h")
	c.advance(lead - 2*time.Second)
	tr.event(agentEvent(taskEnded))
	c.advance(2 * time.Second)
	assert.False(t, tr.idleCompactionDue(c.now()), "the agent is about to read how the task ended")

	tr.event(agentEvent(answer("msg_2", 251_000, "1h")))
	tr.event(agentEvent(`{"type":"result","subtype":"success","is_error":false,"usage":{},` +
		`"origin":{"kind":"task-notification"}}`))
	c.advance(lead)
	assert.True(t, tr.idleCompactionDue(c.now()), "its turn filled the cache again")
}

func TestATaskEndingDuringATurnDoesNotHoldTheIdleCompaction(t *testing.T) {
	tr, c := idleAgent(t, 250_000, "1h")
	_, ok := tr.userSent("c2", "c2", "And the tests?")
	require.True(t, ok)
	tr.event(agentEvent(taskEnded))
	tr.event(agentEvent(answer("msg_2", 251_000, "1h")))
	tr.event(agentEvent(`{"type":"result","subtype":"success","is_error":false,"usage":{},"user_message_uuids":["c2"]}`))

	c.advance(lead)
	assert.True(t, tr.idleCompactionDue(c.now()))
}

func TestACompactionOfTheUserIsNoIdleOne(t *testing.T) {
	_, compact := conversationThenCompact(t)

	for _, item := range final(compact) {
		assert.False(t, item.GetNotice().GetIdle())
	}
}
