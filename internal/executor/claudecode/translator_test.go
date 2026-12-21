package claudecode

import (
	"encoding/json"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/types/known/durationpb"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

const (
	working = hubloov1.SessionState_SESSION_STATE_WORKING
	waiting = hubloov1.SessionState_SESSION_STATE_WAITING

	sending   = hubloov1.ActivityPhase_ACTIVITY_PHASE_SENDING
	thinking  = hubloov1.ActivityPhase_ACTIVITY_PHASE_THINKING
	receiving = hubloov1.ActivityPhase_ACTIVITY_PHASE_RECEIVING
	tool      = hubloov1.ActivityPhase_ACTIVITY_PHASE_TOOL
	stalled   = hubloov1.ActivityPhase_ACTIVITY_PHASE_STALLED
	idle      = hubloov1.ActivityPhase_ACTIVITY_PHASE_IDLE

	running   = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING
	succeeded = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED
	failed    = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_FAILED
	refused   = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_REFUSED
)

// busy returns a translator whose agent works on a first message.
func busy(t *testing.T) (*translator, *clock) {
	t.Helper()
	tr, c := newTestTranslator()
	tr.started()
	_, ok := tr.userSent("c1", "c1", "Why does the login lose next?")
	require.True(t, ok)
	return tr, c
}

func TestStartedSaysTheAgentStarts(t *testing.T) {
	tr, _ := newTestTranslator()

	assert.Equal(t, []executor.Update{executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_STARTING}}, tr.started())
}

func TestReadyLeavesTheAgentWaitingOnce(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.started()
	ready := &runnerv1.Event{Event: &runnerv1.Event_Ready{Ready: &runnerv1.Ready{RunnerVersion: "abc"}}}

	assert.Equal(t, []hubloov1.SessionState{waiting}, states(tr.event(ready)))
	assert.Empty(t, tr.event(ready))
}

func TestReadyKeepsAnAgentAlreadyWorking(t *testing.T) {
	tr, _ := busy(t)

	assert.Empty(t, states(tr.event(&runnerv1.Event{Event: &runnerv1.Event_Ready{Ready: &runnerv1.Ready{}}})))
}

func TestInitGivesTheSessionOfTheAgentWhenItChanges(t *testing.T) {
	tr, _ := newTestTranslator()

	known := ofType[executor.ExecutorSessionKnown](feed(t, tr, "init.jsonl"))

	assert.Equal(t, []executor.ExecutorSessionKnown{
		{ExecutorSessionID: "9d3c2b1a-4e5f-4a6b-8c7d-1e2f3a4b5c6d", Model: "claude-opus-5-5"},
		{ExecutorSessionID: "9d3c2b1a-4e5f-4a6b-8c7d-1e2f3a4b5c6d", Model: "claude-sonnet-5"},
	}, known)
}

func TestTheInitSaysTheFolderOfTheAgentOnceItChanges(t *testing.T) {
	tr, _ := newTestTranslator()

	moved := ofType[executor.CwdChanged](feed(t, tr, "init.jsonl"))

	assert.Equal(t, []executor.CwdChanged{{Cwd: "/Users/me/code/api"}}, moved)
}

func TestAToolCallSaysTheFolderTheAgentMovedToWithinItsTurn(t *testing.T) {
	tr, _ := newTestTranslator()
	feed(t, tr, "init.jsonl")
	folder := func(cwd string) []executor.CwdChanged {
		return ofType[executor.CwdChanged](tr.event(&runnerv1.Event{Event: &runnerv1.Event_WorkingFolder{
			WorkingFolder: &runnerv1.WorkingFolder{Cwd: cwd},
		}}))
	}

	assert.Empty(t, folder("/Users/me/code/api"), "the init already said it")
	assert.Equal(t, []executor.CwdChanged{{Cwd: "/Users/me/code/api/.worktrees/login"}},
		folder("/Users/me/code/api/.worktrees/login"))
	assert.Empty(t, folder("/Users/me/code/api/.worktrees/login"))
	assert.Empty(t, folder(""))
	assert.Equal(t, []executor.CwdChanged{{Cwd: "/Users/me/code/api"}}, folder("/Users/me/code/api"))
}

func TestAMessageSentWhileIdleStartsATurn(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.started()

	updates, ok := tr.userSent("c1", "c1", "Fix the login")

	require.True(t, ok)
	items := upserts(updates)
	require.Len(t, items, 1)
	assert.Equal(t, "itm_1", items[0].GetId())
	assert.Equal(t, testSession, items[0].GetSessionId())
	assert.Equal(t, epoch, items[0].GetCreateTime().AsTime())
	assert.Equal(t, &hubloov1.UserMessage{ClientMessageId: "c1", Text: "Fix the login", Unacknowledged: true}, items[0].GetUserMessage())
	assert.Equal(t, []hubloov1.SessionState{working}, states(updates))
	assert.Equal(t, []hubloov1.ActivityPhase{sending}, phases(updates))
	assert.Equal(t, epoch, activities(updates)[0].GetSince().AsTime())
}

func TestAMessageSentAgainChangesNothing(t *testing.T) {
	tr, _ := busy(t)

	updates, ok := tr.userSent("c1", "c1", "Why does the login lose next?")

	assert.False(t, ok)
	assert.Empty(t, updates)
	assert.True(t, tr.knows("c1"))
	assert.False(t, tr.knows("c2"))
}

func TestMessagesWithoutIdentifierAreAllKept(t *testing.T) {
	tr, _ := newTestTranslator()

	first, ok := tr.userSent("k1", "", "one")
	require.True(t, ok)
	second, ok := tr.userSent("k2", "", "two")
	require.True(t, ok)

	assert.NotEqual(t, upserts(first)[0].GetId(), upserts(second)[0].GetId())
	assert.True(t, upserts(second)[0].GetUserMessage().GetQueued())
}

func TestStreamedTextIsDeltasThenTheFullItem(t *testing.T) {
	tr, c := busy(t)

	updates := feedPaced(t, tr, c, "text_streamed.jsonl")

	items := upserts(updates)
	require.Len(t, items, 3)
	assert.Equal(t, "itm_2", items[0].GetId())
	assert.Empty(t, items[0].GetAgentText().GetText())
	assert.Equal(t, "itm_2", items[1].GetId())
	assert.Equal(t, "The redirect loses the `next` parameter.", items[1].GetAgentText().GetText())
	assert.Empty(t, items[1].GetAgentId())
	assert.Equal(t, []*hubloov1.TextDelta{
		{ItemId: "itm_2", Text: "The redirect "},
		{ItemId: "itm_2", Text: "loses the `next` parameter."},
	}, deltas(updates))
	assert.Equal(t, &hubloov1.TurnEnded{
		InputTokens: 12, OutputTokens: 14, CacheReadTokens: 4000, CacheWriteTokens: 300, DurationMs: 2310,
		ContextTokens: 4326, ContextWindow: 200000,
	}, items[2].GetTurnEnded())
	assert.Equal(t, []executor.TurnEnded{{Error: false}}, ofType[executor.TurnEnded](updates))
	assert.Equal(t, []hubloov1.SessionState{waiting}, states(updates))
	acts := activities(updates)
	// The tokens received grow with each delta, until the usage of the message replaces the estimate.
	assert.Equal(t, []hubloov1.ActivityPhase{sending, receiving, receiving, receiving, receiving, idle}, phases(updates))
	assert.Equal(t, []int64{1, 1, 3, 10, 14, 14}, outputTokens(acts))
	last := acts[len(acts)-1]
	assert.Equal(t, int64(4312), last.GetInputTokens())
	assert.Equal(t, int64(14), last.GetOutputTokens())
	assert.Equal(t, epoch, last.GetSince().AsTime())
}

func TestEveryDeltaOfALongAnswerIsLiveBeforeItsItemCompletes(t *testing.T) {
	tr, c := busy(t)

	updates := feedPaced(t, tr, c, "text_many_deltas.jsonl")

	const answer = "Salut ! Comment puis-je t'aider aujourd'hui ? Je peux lire le code, lancer les tests, " +
		"corriger un bug ou ouvrir une pull request : dis-moi simplement ce dont tu as besoin."
	words := strings.Split(answer, " ")
	got := deltas(updates)
	require.Len(t, got, len(words), "one live delta per text delta of the agent, none batched")
	var streamed strings.Builder
	for _, delta := range got {
		streamed.WriteString(delta.GetText())
	}
	assert.Equal(t, answer, streamed.String())
	// The item shows empty before the first delta, and holds its text only after the last.
	first, last, completed := -1, -1, -1
	for i, u := range updates {
		switch u := u.(type) {
		case executor.Live:
			if u.Event.GetTextDelta() != nil {
				if first < 0 {
					first = i
				}
				last = i
			}
		case executor.ItemUpserted:
			if u.Item.GetAgentText().GetText() == answer && completed < 0 {
				completed = i
			}
		}
	}
	assert.Less(t, last, completed, "every delta comes before the complete item")
	assert.Less(t, first, last)
	// The tokens received grow as the text streams and never go down, the usage that replaces the
	// estimate at the end included.
	var received []int64
	for _, activity := range activities(updates) {
		if activity.GetPhase() == receiving {
			received = append(received, activity.GetOutputTokens())
		}
	}
	require.Greater(t, len(received), len(words)/2, "the tokens received show as the text streams")
	assert.True(t, slices.IsSorted(outputTokens(activities(updates))), "the tokens received go down: %v", received)
	assert.Greater(t, received[len(received)-2], received[0])
	assert.Equal(t, int64(61), received[len(received)-1], "the usage of the message replaces the estimate")
}

func TestTheTokensAloneGoOutAFewTimesASecond(t *testing.T) {
	tr, c := busy(t)
	feedPaced(t, tr, c, "text_streamed.jsonl")
	_, ok := tr.userSent("c2", "c2", "Again")
	require.True(t, ok)
	tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_start","message":{"id":"m2"}}}`))
	started := tr.event(agentEvent(`{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text"}}}`))
	require.Equal(t, []hubloov1.ActivityPhase{receiving}, phases(started))

	// Deltas a few milliseconds apart change the tokens alone: they wait for the interval.
	var updates []executor.Update
	for range 10 {
		c.advance(10 * time.Millisecond)
		updates = append(updates, tr.event(agentEvent(
			`{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"twelve chars"}}}`))...)
	}
	assert.Len(t, deltas(updates), 10)
	assert.Empty(t, activities(updates), "the tokens alone went out with every delta")
	c.advance(activityTokenInterval)
	late := tr.event(agentEvent(
		`{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"twelve chars"}}}`))
	require.Len(t, activities(late), 1)
	assert.Equal(t, int64(33), activities(late)[0].GetOutputTokens())

	// A quiet agent leaves no tokens waiting: the tick sends them.
	c.advance(10 * time.Millisecond)
	assert.Empty(t, activities(tr.event(agentEvent(
		`{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"file_path\":\"a.go\"}"}}}`))))
	c.advance(activityTokenInterval)
	ticked := activities(tr.tick(c.now()))
	require.Len(t, ticked, 1)
	assert.Equal(t, int64(38), ticked[0].GetOutputTokens(), "the input of a tool counts too")

	// The count of the API goes out at once, however soon after.
	c.advance(10 * time.Millisecond)
	counted := activities(tr.event(agentEvent(
		`{"type":"stream_event","event":{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":45}}}`)))
	require.Len(t, counted, 1)
	assert.Equal(t, int64(45), counted[0].GetOutputTokens())
}

func TestDeltasAreLiveEventsOfTheSession(t *testing.T) {
	tr, _ := busy(t)

	for _, u := range feed(t, tr, "text_streamed.jsonl") {
		if live, ok := u.(executor.Live); ok {
			assert.Equal(t, testSession, live.Event.GetSessionId())
		}
	}
}

func TestToolCallsRunThenSucceedOrFail(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "tools.jsonl")

	first := upserts(updates)
	assert.Equal(t, running, first[0].GetToolCall().GetStatus())
	assert.JSONEq(t, `{"command":"go test ./internal/auth/...","description":"Run the tests of the auth package"}`,
		first[0].GetToolCall().GetInputJson())
	items := final(updates)
	require.Len(t, items, 3)
	bash := toolCall(t, items, "toolu_01Bash")
	assert.Equal(t, "Bash", bash.GetName())
	assert.Equal(t, succeeded, bash.GetStatus())
	assert.Equal(t, "ok  \tgithub.com/acme/api/internal/auth\t0.412s", bash.GetOutput())
	assert.Empty(t, bash.GetFilePath())
	grep := toolCall(t, items, "toolu_01Grep")
	assert.Equal(t, failed, grep.GetStatus())
	assert.Equal(t, "Exit code 2\nregex parse error: unclosed group", grep.GetOutput())
	assert.Equal(t, "The login flow:\n[image]", toolCall(t, items, "toolu_01Read").GetOutput())
	assert.Equal(t, []hubloov1.ActivityPhase{tool, tool, tool, sending, tool, sending}, phases(updates))
	tools := []string{}
	for _, a := range activities(updates) {
		tools = append(tools, a.GetTool())
	}
	assert.Equal(t, []string{"Bash", "Grep", "Bash", "", "Read", ""}, tools)
}

func TestEditsCarryTheirDiff(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "edits.jsonl")

	first := upserts(updates)[0].GetToolCall()
	assert.True(t, strings.HasPrefix(first.GetDiff(), "--- /Users/me/code/api/internal/auth/redirect.go\n"))
	assert.Contains(t, first.GetDiff(), "@@ -1,3 +1,4 @@\n")
	items := final(updates)
	edit := toolCall(t, items, "toolu_01Edit")
	assert.Equal(t, succeeded, edit.GetStatus())
	assert.Equal(t, "/Users/me/code/api/internal/auth/redirect.go", edit.GetFilePath())
	assert.Equal(t, int32(2), edit.GetLinesAdded())
	assert.Equal(t, int32(1), edit.GetLinesRemoved())
	assert.Equal(t, "--- /Users/me/code/api/internal/auth/redirect.go\n"+
		"+++ /Users/me/code/api/internal/auth/redirect.go\n"+
		"@@ -41,3 +41,4 @@\n"+
		" func redirectTo(w http.ResponseWriter, r *http.Request) {\n"+
		"-\thttp.Redirect(w, r, \"/\", http.StatusFound)\n"+
		"+\tnext := r.URL.Query().Get(\"next\")\n"+
		"+\thttp.Redirect(w, r, safe(next), http.StatusFound)\n"+
		" }\n", edit.GetDiff())
	notebook := toolCall(t, items, "toolu_01Notebook")
	assert.Equal(t, succeeded, notebook.GetStatus())
	assert.Equal(t, "/Users/me/code/api/notebooks/redirects.ipynb", notebook.GetFilePath())
	assert.Empty(t, notebook.GetDiff())
	assert.Zero(t, notebook.GetLinesAdded())
	write := toolCall(t, items, "toolu_01Write")
	assert.Equal(t, int32(4), write.GetLinesAdded())
	assert.Contains(t, write.GetDiff(), "@@ -0,0 +1,4 @@\n+package auth\n+\n")
	broken := toolCall(t, items, "toolu_01EditFail")
	assert.Equal(t, failed, broken.GetStatus())
	assert.Equal(t, int32(1), broken.GetLinesAdded())
	assert.Equal(t, int32(1), broken.GetLinesRemoved())
}

func TestExitPlanModeIsAPlan(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "plan.jsonl")

	items := upserts(updates)
	require.Len(t, items, 2)
	assert.Equal(t, items[0].GetId(), items[1].GetId())
	assert.True(t, strings.HasSuffix(items[0].GetPlan().GetText(), "3. Test both."))
	assert.True(t, strings.HasSuffix(items[1].GetPlan().GetText(), "4. Document it."))
	assert.Equal(t, sending, activities(updates)[len(activities(updates))-1].GetPhase())
}

func TestSubAgentItemsCarryTheirAgent(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "subagent.jsonl")

	items := final(updates)
	require.Len(t, items, 3)
	agent := toolCall(t, items, "toolu_01Agent")
	assert.Equal(t, succeeded, agent.GetStatus())
	assert.Equal(t, "Two callers: login.go passes next, logout.go does not.", agent.GetOutput())
	assert.Empty(t, items[0].GetAgentId())
	assert.Equal(t, "toolu_01Agent", items[1].GetAgentId())
	assert.Equal(t, "Searching the callers.", items[1].GetAgentText().GetText())
	assert.Equal(t, "toolu_01Agent", items[2].GetAgentId())
	assert.Equal(t, succeeded, items[2].GetToolCall().GetStatus())
	assert.Equal(t, []hubloov1.ActivityPhase{tool, sending}, phases(updates))
	assert.Equal(t, "Agent", activities(updates)[0].GetTool())
	assert.Zero(t, activities(updates)[1].GetInputTokens())
}

func TestThinkingAndTokensShowInTheActivity(t *testing.T) {
	tr, c := busy(t)

	updates := feedPaced(t, tr, c, "thinking.jsonl")

	assert.Empty(t, upserts(updates))
	assert.Equal(t, []hubloov1.ActivityPhase{sending, thinking, thinking, receiving, receiving, receiving}, phases(updates))
	acts := activities(updates)
	assert.Equal(t, int64(250), acts[2].GetOutputTokens())
	assert.Equal(t, int64(255), acts[4].GetOutputTokens(), "the input of the tool counts as it streams")
	assert.Equal(t, int64(1020), acts[5].GetInputTokens())
	assert.Equal(t, int64(300), acts[5].GetOutputTokens())
}

func TestAFailedTurnStillWaitsForTheUser(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "result_error.jsonl")

	items := upserts(updates)
	require.Len(t, items, 1)
	assert.Equal(t, &hubloov1.TurnEnded{
		InputTokens: 310, OutputTokens: 2900, CacheReadTokens: 82000, CacheWriteTokens: 4100,
		DurationMs: 51234, Error: true,
	}, items[0].GetTurnEnded())
	assert.Equal(t, []executor.TurnEnded{{Error: true}}, ofType[executor.TurnEnded](updates))
	assert.Equal(t, []hubloov1.SessionState{waiting}, states(updates))
}

// context.jsonl is the stream of a real turn of two tool calls, trimmed to the fields the
// translator reads and anonymized, with a sub-agent on another model added.
func TestTheContextIsTheLastRequestOfTheAgentInARealTurn(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "context.jsonl")

	turns := ofType[executor.TurnEnded](updates)
	require.Len(t, turns, 1)
	var ended *hubloov1.TurnEnded
	for _, item := range upserts(updates) {
		if item.GetTurnEnded() != nil {
			ended = item.GetTurnEnded()
		}
	}
	require.NotNil(t, ended)
	// The cost sums every request of the turn, sub-agents included.
	assert.Equal(t, int64(15), ended.GetInputTokens())
	assert.Equal(t, int64(60892), ended.GetCacheReadTokens())
	assert.Equal(t, int64(42611), ended.GetCacheWriteTokens())
	assert.Equal(t, int64(2+16+3+7), ended.GetOutputTokens())
	// The context is what the last request of the agent read and wrote, in the window of its model.
	assert.Equal(t, int64(2+30535+76+3), ended.GetContextTokens())
	assert.Equal(t, int64(1_000_000), ended.GetContextWindow())
}

func TestTheContextIsUnknownWithoutARequest(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "result_folded.jsonl")

	items := upserts(updates)
	ended := items[len(items)-1].GetTurnEnded()
	require.NotNil(t, ended)
	assert.Zero(t, ended.GetContextTokens())
	assert.Zero(t, ended.GetContextWindow())
}

func TestTheContextWindowFallsBackToTheModelsOfTheResult(t *testing.T) {
	tr, _ := newTestTranslator()

	tr.model = "claude-opus-5-5"
	assert.Equal(t, int64(1_000_000), tr.contextWindow(map[string]sdkModelUsage{
		"claude-opus-5-5": {ContextWindow: 1_000_000}, "claude-haiku-5-5": {ContextWindow: 200_000},
	}))
	tr.model = "opus"
	assert.Equal(t, int64(200_000), tr.contextWindow(map[string]sdkModelUsage{"claude-opus-5-5": {ContextWindow: 200_000}}))
	assert.Equal(t, int64(1_000_000), tr.contextWindow(map[string]sdkModelUsage{
		"claude-opus-5-5": {ContextWindow: 1_000_000}, "claude-haiku-5-5": {ContextWindow: 200_000},
	}))
	assert.Zero(t, tr.contextWindow(nil))
}

func TestASyntheticMessageLeavesTheContextAndItsModelAlone(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"assistant","message":{"id":"m1","model":"claude-haiku-5-5","content":[],` +
		`"usage":{"input_tokens":100,"output_tokens":20}}}`))
	tr.event(agentEvent(`{"type":"assistant","message":{"id":"m2","model":"<synthetic>","content":[],` +
		`"usage":{"input_tokens":0,"output_tokens":0}}}`))

	tr.event(agentEvent(`{"type":"result","subtype":"success","modelUsage":` +
		`{"claude-haiku-5-5":{"contextWindow":1000000},"claude-sonnet-5-5":{"contextWindow":200000}}}`))

	assert.Equal(t, int64(120), tr.contextTokens)
	assert.Equal(t, "claude-haiku-5-5", tr.contextModel)
	assert.Equal(t, executor.Usage{ContextTokens: 120, ContextWindow: 1_000_000}, tr.usage)
}

func TestAFailureToStartFailsTheSession(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "result_fatal.jsonl")

	assert.Equal(t, []hubloov1.SessionState{hubloov1.SessionState_SESSION_STATE_FAILED}, states(updates))
}

func TestQueuedMessagesLeaveTheQueueWhenTheAgentTakesThem(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.started()
	tr.userSent("2b7e1c4a-8f3d-4e6b-9a1c-5d2e7f8a9b01", "2b7e1c4a-8f3d-4e6b-9a1c-5d2e7f8a9b01", "Fix the login")
	second, _ := tr.userSent("2b7e1c4a-8f3d-4e6b-9a1c-5d2e7f8a9b02", "2b7e1c4a-8f3d-4e6b-9a1c-5d2e7f8a9b02", "And logout too")
	third, _ := tr.userSent("2b7e1c4a-8f3d-4e6b-9a1c-5d2e7f8a9b03", "2b7e1c4a-8f3d-4e6b-9a1c-5d2e7f8a9b03", "Then run the tests")

	assert.True(t, upserts(second)[0].GetUserMessage().GetQueued())
	assert.True(t, upserts(third)[0].GetUserMessage().GetQueued())
	assert.Empty(t, states(second))

	items := upserts(feed(t, tr, "queued.jsonl"))

	require.Len(t, items, 3)
	assert.Equal(t, "And logout too", items[0].GetUserMessage().GetText())
	assert.False(t, items[0].GetUserMessage().GetQueued())
	assert.Equal(t, "Noted, I will also cover logout.", items[1].GetAgentText().GetText())
	assert.Equal(t, "Then run the tests", items[2].GetUserMessage().GetText())
	assert.False(t, items[2].GetUserMessage().GetQueued())
}

func TestAMessageSentNowLeavesTheQueueFirst(t *testing.T) {
	tr, _ := busy(t)
	tr.userSent("c2", "c2", "And logout too")
	tr.userSent("c3", "c3", "Stop, do this instead")
	tr.next("c3")
	tr.next("c3")
	tr.next("unknown")
	feed(t, tr, "result_error.jsonl")

	updates := feed(t, tr, "thinking.jsonl")

	var taken []string
	for _, item := range upserts(updates) {
		if message := item.GetUserMessage(); message != nil {
			taken = append(taken, message.GetClientMessageId())
		}
	}
	assert.Equal(t, []string{"c3"}, taken)
}

func TestMessagesSentNowLeaveTheQueueInTheOrderTheyCame(t *testing.T) {
	tr, _ := busy(t)
	tr.userSent("c2", "c2", "And logout too")
	tr.userSent("c3", "c3", "First now")
	tr.next("c3")
	tr.userSent("c4", "c4", "Second now")
	tr.next("c4")

	var taken []string
	for range 3 {
		feed(t, tr, "result_error.jsonl")
		for _, item := range upserts(feed(t, tr, "thinking.jsonl")) {
			if message := item.GetUserMessage(); message != nil {
				taken = append(taken, message.GetClientMessageId())
			}
		}
	}

	assert.Equal(t, []string{"c3", "c4", "c2"}, taken)
}

func TestEachTurnTakesTheNextMessageLeftInTheQueue(t *testing.T) {
	tr, _ := busy(t)
	tr.userSent("c2", "c2", "And logout too")
	tr.userSent("c3", "c3", "Then run the tests")
	feed(t, tr, "result_error.jsonl")

	updates := feed(t, tr, "thinking.jsonl")

	var taken []string
	for _, item := range upserts(updates) {
		if message := item.GetUserMessage(); message != nil {
			assert.False(t, message.GetQueued())
			taken = append(taken, message.GetClientMessageId())
		}
	}
	assert.Equal(t, []string{"c2"}, taken)
	assert.Equal(t, []hubloov1.SessionState{working}, states(updates))
}

func TestAnInterruptedTextKeepsWhatWasWritten(t *testing.T) {
	tr, _ := busy(t)

	items := final(feed(t, tr, "interrupted.jsonl"))

	require.Len(t, items, 2)
	assert.Equal(t, "I will start by", items[0].GetAgentText().GetText())
	assert.False(t, items[1].GetTurnEnded().GetError())
}

func TestTheToolsOfHublooAndTheTasksAreHidden(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "hidden.jsonl")

	assert.Empty(t, upserts(updates))
	assert.Empty(t, phases(updates))
}

func TestASearchThatOnlyLoadsTheToolsOfHublooIsHidden(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "toolsearch.jsonl")

	var shown []string
	for _, it := range upserts(updates) {
		shown = append(shown, it.GetToolCall().GetToolUseId())
	}
	assert.NotContains(t, shown, "toolu_01Load")
	assert.Contains(t, shown, "toolu_01Mixed")
	assert.Contains(t, shown, "toolu_01Search")
}

func TestASearchThatRequiresTheServerOfHublooIsHidden(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "toolsearch.jsonl")

	var shown []string
	for _, it := range upserts(updates) {
		shown = append(shown, it.GetToolCall().GetToolUseId())
	}
	assert.NotContains(t, shown, "toolu_01Cards", "the search the system prompt asks for is hidden, its result with it")
	assert.Contains(t, shown, "toolu_01Other", "a search that requires another server shows")
}

func TestToolsDeniedWithoutAskingAreRefused(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "denied.jsonl")

	items := upserts(updates)
	require.Len(t, items, 4)
	assert.Equal(t, running, items[0].GetToolCall().GetStatus())
	assert.Equal(t, refused, items[1].GetToolCall().GetStatus())
	assert.Equal(t, refused, items[2].GetToolCall().GetStatus())
	assert.Equal(t, "Permission to use Bash has been denied.", items[2].GetToolCall().GetOutput())
	assert.Equal(t, "toolu_01Later", items[3].GetToolCall().GetToolUseId())
	assert.Equal(t, refused, items[3].GetToolCall().GetStatus())
}

// readUse is the assistant message of a Read of the agent, and readResult its answer.
func readUse(id, path string) string {
	return `{"type":"assistant","message":{"id":"msg_` + id + `","content":[{"type":"tool_use","id":"` + id +
		`","name":"Read","input":{"file_path":"` + path + `"}}]},"parent_tool_use_id":null}`
}

func readResult(id, content string, isError bool) string {
	errorField := ""
	if isError {
		errorField = `,"is_error":true`
	}
	return `{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"` + id +
		`","content":"` + content + `"` + errorField + `}]},"parent_tool_use_id":null}`
}

func TestACallThatAnswersWithoutAnErrorRanDespiteADenial(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(readUse("toolu_R1", "/w/cart.go")))
	tr.event(agentEvent(`{"type":"system","subtype":"permission_denied","tool_name":"Read","tool_use_id":"toolu_R1","message":"denied"}`))

	items := final(tr.event(agentEvent(readResult("toolu_R1", "package cart", false))))

	assert.Equal(t, succeeded, toolCall(t, items, "toolu_R1").GetStatus())
}

func TestAReadOfAFileUnchangedSinceItWasReadSucceeds(t *testing.T) {
	tr, _ := busy(t)
	var updates []executor.Update
	for id, content := range map[string]string{
		"toolu_U1": "File unchanged since last read. The content from the earlier Read tool_result is still current.",
		"toolu_U2": "Wasted call \\u2014 file unchanged since your last Read. Refer to that earlier tool_result instead.",
		"toolu_U3": "<system-reminder>This file is already in your context</system-reminder>",
		"toolu_F1": "<tool_use_error>File does not exist.</tool_use_error>",
	} {
		updates = append(updates, tr.event(agentEvent(readUse(id, "/w/cart.go")))...)
		updates = append(updates, tr.event(agentEvent(readResult(id, content, true)))...)
	}

	items := final(updates)
	assert.Equal(t, succeeded, toolCall(t, items, "toolu_U1").GetStatus())
	assert.Equal(t, succeeded, toolCall(t, items, "toolu_U2").GetStatus())
	assert.Equal(t, succeeded, toolCall(t, items, "toolu_U3").GetStatus())
	assert.Equal(t, failed, toolCall(t, items, "toolu_F1").GetStatus())
}

func TestOnlyAReadFindsItsFileUnchanged(t *testing.T) {
	assert.True(t, alreadyRead("Read", "  File unchanged since last read."))
	assert.False(t, alreadyRead("Bash", "File unchanged since last read."))
	assert.False(t, alreadyRead("Read", "File does not exist."))
}

func permissionEvent(requestID, toolUseID string) *runnerv1.Event {
	return &runnerv1.Event{Event: &runnerv1.Event_PermissionRequest{PermissionRequest: &runnerv1.PermissionRequest{
		RequestId: requestID, ToolName: "Bash", InputJson: `{"command":"rm -rf build"}`, ToolUseId: toolUseID,
	}}}
}

const rmToolUse = `{"type":"assistant","message":{"id":"msg_P","content":[{"type":"tool_use","id":"toolu_P","name":"Bash","input":{"command":"rm -rf build"}}]},"parent_tool_use_id":null}`

const rmToolResult = `{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_P","content":"The user doesn't want to proceed with this tool use.","is_error":true}]},"parent_tool_use_id":null}`

func TestAPermissionWaitsForTheUserThenResumes(t *testing.T) {
	tr, c := busy(t)
	tr.event(agentEvent(rmToolUse))

	pending := tr.event(permissionEvent("per_1", "toolu_P"))

	want := &hubloov1.PermissionRequest{
		RequestId: "per_1", ToolName: "Bash", InputJson: `{"command":"rm -rf build"}`, Kind: hubloov1.PermissionKind_PERMISSION_KIND_TOOL,
	}
	require.Len(t, ofType[executor.PermissionPending](pending), 1)
	assert.Equal(t, want.String(), ofType[executor.PermissionPending](pending)[0].Request.String())
	assert.Equal(t, []hubloov1.SessionState{waiting}, states(pending))
	_, waits := tr.pendingPermission("per_1")
	assert.True(t, waits)
	c.advance(time.Hour)
	assert.Empty(t, tr.tick(c.now()))

	answered := tr.answered("per_1", false)

	resolved := ofType[executor.PermissionResolved](answered)
	require.Len(t, resolved, 1)
	assert.False(t, resolved[0].Allowed)
	assert.Equal(t, "per_1", resolved[0].Request.GetRequestId())
	assert.Equal(t, []hubloov1.SessionState{working}, states(answered))
	_, waits = tr.pendingPermission("per_1")
	assert.False(t, waits)
	result := upserts(tr.event(agentEvent(rmToolResult)))
	assert.Equal(t, refused, result[0].GetToolCall().GetStatus())
}

func TestAnAllowedToolRunsOn(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(rmToolUse))
	tr.event(permissionEvent("per_1", "toolu_P"))

	answered := tr.answered("per_1", true)

	assert.True(t, ofType[executor.PermissionResolved](answered)[0].Allowed)
	result := upserts(tr.event(agentEvent(strings.Replace(rmToolResult, `"is_error":true`, `"is_error":false`, 1))))
	assert.Equal(t, succeeded, result[0].GetToolCall().GetStatus())
}

func TestAnswersToUnknownRequestsAreIgnored(t *testing.T) {
	tr, _ := busy(t)

	assert.Empty(t, tr.answered("per_9", true))
	assert.Empty(t, tr.event(permissionEvent("", "toolu_P")))
}

func TestTheAgentStallsWhenTheModelStaysSilent(t *testing.T) {
	tr, c := busy(t)

	c.advance(10 * time.Second)
	assert.Empty(t, tr.tick(c.now()))
	c.advance(20 * time.Second)
	assert.Equal(t, []hubloov1.ActivityPhase{stalled}, phases(tr.tick(c.now())))
	c.advance(10 * time.Second)
	assert.Empty(t, tr.tick(c.now()))

	updates := feed(t, tr, "thinking.jsonl")

	assert.Equal(t, sending, phases(updates)[0])
}

func TestARunningToolNeverStalls(t *testing.T) {
	tr, c := busy(t)
	feed(t, tr, "tools.jsonl")
	tr.event(agentEvent(rmToolUse))

	c.advance(time.Hour)

	assert.Empty(t, tr.tick(c.now()))
}

func TestAWaitingToolIsNeverStalled(t *testing.T) {
	tr, c := busy(t)
	called := tr.event(agentEvent(`{"type":"assistant","message":{"id":"msg_A","content":[{"type":"tool_use",` +
		`"id":"toolu_A","name":"mcp__hubloo__ask_choice","input":{}}]},"parent_tool_use_id":null}`))

	c.advance(time.Hour)
	ticked := tr.tick(c.now())

	assert.Empty(t, upserts(called), "the call stays hidden")
	assert.NotContains(t, phases(ticked), stalled)
	assert.Equal(t, tool, tr.activity.phase)
	assert.Empty(t, tr.activity.tool, "the name of the call stays hidden too")
	tr.event(agentEvent(`{"type":"user","message":{"role":"user","content":[{"type":"tool_result",` +
		`"tool_use_id":"toolu_A","content":"The user chose: Staging"}]},"parent_tool_use_id":null}`))
	assert.Equal(t, sending, tr.activity.phase, "its result hands the turn back to the model")
}

func TestAnIdleAgentNeverStalls(t *testing.T) {
	tr, c := newTestTranslator()
	tr.started()

	c.advance(time.Hour)

	assert.Empty(t, tr.tick(c.now()))
}

func TestAnIdleStateEndsATurnLeftWithoutResult(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"system","subtype":"session_state_changed","state":"idle"}`))

	assert.Equal(t, []hubloov1.SessionState{waiting}, states(updates))
	assert.Equal(t, []hubloov1.ActivityPhase{idle}, phases(updates))
}

func TestAStatusOfAnIdleAgentChangesNothing(t *testing.T) {
	tr, _ := newTestTranslator()

	assert.Empty(t, tr.event(agentEvent(`{"type":"system","subtype":"status","status":"compacting"}`)))
	assert.Empty(t, tr.event(agentEvent(`{"type":"system","subtype":"thinking_tokens","estimated_tokens":5}`)))
}

func TestExitedEndsTheRun(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_X"}}}`))
	tr.event(agentEvent(`{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text"}}}`))
	tr.event(agentEvent(`{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"half"}}}`))

	updates := tr.event(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "failed", Error: "boom"}}})

	assert.Equal(t, "half", upserts(updates)[0].GetAgentText().GetText())
	assert.Equal(t, []executor.Exited{{Reason: executor.ExitFailed, Error: "boom"}}, ofType[executor.Exited](updates))
	assert.Equal(t, []hubloov1.ActivityPhase{idle}, phases(updates))
}

func TestAnUnknownExitReasonIsLost(t *testing.T) {
	tr, _ := newTestTranslator()

	updates := tr.event(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "weird", Error: "secret"}}})

	assert.Equal(t, []executor.Exited{{Reason: executor.ExitLost, Error: "the runner exited with an unknown reason"}},
		ofType[executor.Exited](updates), "the text of the runner is never kept for a lost run, whose error is logged")
	done, _ := newTestTranslator()
	assert.Equal(t, []executor.Exited{{Reason: executor.ExitDone}},
		ofType[executor.Exited](done.event(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "done", Error: "secret"}}})))
	gone, _ := newTestTranslator()
	assert.Equal(t, []executor.Exited{{Reason: executor.ExitLost}}, ofType[executor.Exited](gone.lost("")))
}

func TestMalformedAndUnknownMessagesChangeNothing(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.started()

	updates := feed(t, tr, "malformed.jsonl")

	// Only the one tool call with an id survives, without its missing input.
	items := final(updates)
	require.Len(t, items, 1)
	assert.Equal(t, &hubloov1.ToolCall{
		ToolUseId: "toolu_NoInput", Name: "Edit", InputJson: "{}", Status: succeeded, StartTime: timestamppb.New(epoch),
	}, items[0].GetToolCall())
	assert.Empty(t, ofType[executor.ExecutorSessionKnown](updates))
	assert.Empty(t, tr.event(&runnerv1.Event{}))
}

func TestALongOutputIsCut(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(rmToolUse))
	long := strings.Repeat("a", 50<<10) + strings.Repeat("z", 50<<10)
	content, err := json.Marshal(long)
	require.NoError(t, err)

	items := upserts(tr.event(agentEvent(strings.Replace(rmToolResult,
		`"The user doesn't want to proceed with this tool use."`, string(content), 1))))

	output := items[0].GetToolCall().GetOutput()
	assert.Less(t, len(output), maxOutput+64)
	assert.True(t, strings.HasPrefix(output, "aaa"))
	assert.True(t, strings.HasSuffix(output, "zzz"))
	assert.Contains(t, output, "[… 36864 bytes cut …]")
}

func TestUpsertedItemsAreCopies(t *testing.T) {
	tr, _ := busy(t)
	first := upserts(tr.event(agentEvent(rmToolUse)))[0]

	tr.event(agentEvent(rmToolResult))

	assert.Equal(t, running, first.GetToolCall().GetStatus())
}

func TestExitedIsTheLastUpdateAndComesOnce(t *testing.T) {
	tr, _ := busy(t)
	exited := &runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "done"}}}

	updates := tr.event(exited)

	require.Len(t, updates, 2)
	assert.Equal(t, []hubloov1.ActivityPhase{idle}, phases(updates[:1]))
	assert.Equal(t, executor.Exited{Reason: executor.ExitDone}, updates[1])
	assert.Empty(t, tr.event(exited))
	assert.Empty(t, tr.lost(""))
	assert.Empty(t, tr.event(agentEvent(rmToolUse)))
}

func TestARunnerGoneAfterStopWasStopped(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.stop()

	assert.Equal(t, []executor.Update{executor.Exited{Reason: executor.ExitStopped}}, tr.lost(""))
}

func TestARunnerThatFailsAfterStopWasStopped(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.stop()

	updates := tr.event(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "failed", Error: "aborted"}}})

	assert.Equal(t, []executor.Exited{{Reason: executor.ExitStopped, FailedWhileStopping: true}}, ofType[executor.Exited](updates))
	stopped, _ := newTestTranslator()
	stopped.stop()
	assert.Equal(t, []executor.Exited{{Reason: executor.ExitStopped, FailedWhileStopping: true}},
		ofType[executor.Exited](stopped.event(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "stopped", Error: "Claude Code process exited with code 1"}}})),
		"the text of the runner is dropped")
	quiet, _ := newTestTranslator()
	quiet.stop()
	assert.Equal(t, []executor.Exited{{Reason: executor.ExitStopped}},
		ofType[executor.Exited](quiet.event(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "done"}}})))
	unasked, _ := newTestTranslator()
	assert.Equal(t, []executor.Exited{{Reason: executor.ExitStopped}},
		ofType[executor.Exited](unasked.event(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "stopped", Error: "secret"}}})))
}

func TestAnInterruptedTurnDropsItsPendingPermissions(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(rmToolUse))
	tr.event(permissionEvent("per_1", "toolu_P"))

	ended := feed(t, tr, "result_error.jsonl")

	resolved := ofType[executor.PermissionResolved](ended)
	require.Len(t, resolved, 1)
	assert.Equal(t, "per_1", resolved[0].Request.GetRequestId())
	assert.False(t, resolved[0].Allowed)
	_, waits := tr.pendingPermission("per_1")
	assert.False(t, waits)
	next, ok := tr.userSent("c2", "c2", "Do something else")
	require.True(t, ok)
	assert.Equal(t, []hubloov1.SessionState{working}, states(next))
}

func TestAnEndedRunDropsItsPendingPermissions(t *testing.T) {
	tr, _ := busy(t)
	tr.event(permissionEvent("per_1", ""))

	updates := tr.lost("")

	require.Len(t, ofType[executor.PermissionResolved](updates), 1)
	assert.IsType(t, executor.Exited{}, updates[len(updates)-1])
}

func TestAMessageStampedOnTheResultLeavesTheQueue(t *testing.T) {
	tr, _ := busy(t)
	tr.userSent("c2", "c2", "And logout too")

	updates := feed(t, tr, "result_folded.jsonl")

	items := upserts(updates)
	require.Len(t, items, 2)
	assert.Equal(t, "c2", items[0].GetUserMessage().GetClientMessageId())
	assert.False(t, items[0].GetUserMessage().GetQueued())
	assert.NotNil(t, items[1].GetTurnEnded())
}

func TestAnAgentThatStampsTakesOnlyWhatItStamps(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"assistant","message":{"id":"m1","content":[]},"user_message_uuids":["c1"]}`))
	tr.userSent("c2", "c2", "And logout too")
	feed(t, tr, "result_error.jsonl")

	next := tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_start","message":{"id":"m2"}}}`))

	assert.Equal(t, []hubloov1.SessionState{working}, states(next))
	assert.Empty(t, upserts(next))
	taken := upserts(tr.event(agentEvent(`{"type":"assistant","message":{"id":"m2","content":[]},"user_message_uuid":"c2"}`)))
	require.Len(t, taken, 1)
	assert.False(t, taken[0].GetUserMessage().GetQueued())
}

func TestADetachedCallKeepsRunning(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"toolu_W","name":"WebFetch","input":{"url":"https://example.com"}}]}}`))

	updates := tr.event(agentEvent(`{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_W","content":"Running in the background."}]},"tool_use_result":{"detachedToolCall":true}}`))

	assert.Empty(t, upserts(updates))
	assert.Equal(t, []hubloov1.ActivityPhase{sending}, phases(updates))
	done := upserts(tr.event(agentEvent(`{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_W","content":"Example Domain"}]}}`)))
	require.Len(t, done, 1)
	assert.Equal(t, succeeded, done[0].GetToolCall().GetStatus())
	assert.Equal(t, "Example Domain", done[0].GetToolCall().GetOutput())
}

func TestAStagedEditAppliesNoDiff(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"toolu_S","name":"Edit","input":{"file_path":"/a.go","old_string":"a","new_string":"b"}}]}}`))

	items := upserts(tr.event(agentEvent(`{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_S","content":"The edit waits for review."}]},"tool_use_result":{"filePath":"/a.go","staged":true,"structuredPatch":[{"oldStart":1,"oldLines":1,"newStart":1,"newLines":1,"lines":["-a","+b"]}]}}`)))

	call := items[0].GetToolCall()
	assert.Equal(t, succeeded, call.GetStatus())
	assert.Equal(t, "/a.go", call.GetFilePath())
	assert.Empty(t, call.GetDiff())
	assert.Zero(t, call.GetLinesAdded())
	assert.Zero(t, call.GetLinesRemoved())
}

func TestASupersedingMessageWithdrawsTheItemsItReplaces(t *testing.T) {
	tr, _ := busy(t)
	first := upserts(tr.event(agentEvent(`{"type":"assistant","uuid":"u1","message":{"id":"m1","content":[{"type":"text","text":"I cannot help with that."},{"type":"tool_use","id":"toolu_R","name":"Bash","input":{"command":"ls"}}]}}`)))
	require.Len(t, first, 2)

	updates := tr.event(agentEvent(`{"type":"assistant","uuid":"u2","supersedes":["u1","unknown"],"message":{"id":"m2","content":[{"type":"text","text":"Here is the listing."}]}}`))

	items := upserts(updates)
	require.Len(t, items, 3)
	assert.Equal(t, first[0].GetId(), items[0].GetId())
	assert.Nil(t, items[0].GetContent())
	assert.Equal(t, first[1].GetId(), items[1].GetId())
	assert.Nil(t, items[1].GetContent())
	assert.Equal(t, "Here is the listing.", items[2].GetAgentText().GetText())
	assert.Equal(t, []hubloov1.ActivityPhase{sending}, phases(updates))
}

func TestAHugeInputIsCut(t *testing.T) {
	tr, _ := busy(t)
	content, err := json.Marshal(strings.Repeat("x", 300<<10))
	require.NoError(t, err)

	items := upserts(tr.event(agentEvent(`{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"toolu_B","name":"Write","input":{"file_path":"/b.txt","content":` + string(content) + `}}]}}`)))

	call := items[0].GetToolCall()
	assert.Less(t, len(call.GetInputJson()), maxInput+64)
	assert.Less(t, len(call.GetDiff()), maxDiff+64)
}

func TestACompactionNeverStalls(t *testing.T) {
	tr, c := busy(t)
	tr.event(agentEvent(`{"type":"system","subtype":"status","status":"compacting"}`))

	c.advance(time.Hour)
	assert.Empty(t, tr.tick(c.now()))

	tr.event(agentEvent(`{"type":"system","subtype":"status","status":null,"compact_result":"success"}`))
	c.advance(time.Hour)
	assert.Equal(t, []hubloov1.ActivityPhase{stalled}, phases(tr.tick(c.now())))
}

func TestATextBlockCutBeforeAnyTextNeverShows(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_E"}}}`))
	started := tr.event(agentEvent(`{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text"}}}`))
	tr.event(agentEvent(`{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"text"}}}`))

	completed := tr.event(agentEvent(`{"type":"assistant","message":{"id":"msg_E","content":[{"type":"text","text":""}]}}`))
	ended := feed(t, tr, "result_error.jsonl")

	assert.Empty(t, upserts(started))
	assert.Empty(t, upserts(completed))
	items := upserts(ended)
	require.Len(t, items, 1)
	assert.NotNil(t, items[0].GetTurnEnded())
}

func TestTheCallsStillRunningEndWithTheRun(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(rmToolUse))
	tr.event(agentEvent(`{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"toolu_Done","name":"Read","input":{}}]}}`))
	tr.event(agentEvent(`{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_Done","content":"ok"}]}}`))

	updates := tr.lost("")

	items := upserts(updates)
	require.Len(t, items, 1)
	assert.Equal(t, "toolu_P", items[0].GetToolCall().GetToolUseId())
	assert.Equal(t, failed, items[0].GetToolCall().GetStatus())
	assert.IsType(t, executor.Exited{}, updates[len(updates)-1])
}

func TestACancelledPermissionNoLongerWaits(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(rmToolUse))
	tr.event(permissionEvent("per_1", "toolu_P"))

	updates := tr.event(&runnerv1.Event{Event: &runnerv1.Event_PermissionCancelled{
		PermissionCancelled: &runnerv1.PermissionCancelled{RequestId: "per_1"},
	}})

	resolved := ofType[executor.PermissionResolved](updates)
	require.Len(t, resolved, 1)
	assert.Equal(t, "per_1", resolved[0].Request.GetRequestId())
	assert.False(t, resolved[0].Allowed)
	assert.Equal(t, []hubloov1.SessionState{working}, states(updates))
	_, waits := tr.pendingPermission("per_1")
	assert.False(t, waits)
	assert.Empty(t, tr.event(&runnerv1.Event{Event: &runnerv1.Event_PermissionCancelled{
		PermissionCancelled: &runnerv1.PermissionCancelled{RequestId: "per_1"},
	}}))
	result := upserts(tr.event(agentEvent(rmToolResult)))
	assert.Equal(t, failed, result[0].GetToolCall().GetStatus(), "cancelled is not refused by the user")
}

func TestTheModeOfTheAgentFollowsTheRunner(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(&runnerv1.Event{Event: &runnerv1.Event_PermissionModeChanged{
		PermissionModeChanged: &runnerv1.PermissionModeChanged{Mode: "acceptEdits"},
	}})

	assert.Equal(t, []executor.Update{executor.ModeChanged{Mode: "acceptEdits"}}, updates)
}

func TestADroppedPermissionIsNotARefusal(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(rmToolUse))
	tr.event(permissionEvent("per_1", "toolu_P"))
	feed(t, tr, "result_error.jsonl")

	result := upserts(tr.event(agentEvent(rmToolResult)))

	require.Len(t, result, 1)
	assert.Equal(t, failed, result[0].GetToolCall().GetStatus(), "dropped is not refused by the user")
}

func TestTheRetriesOfAnUnreachableAPIShowInTheActivityThenEndInANotice(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "api_unreachable.jsonl")

	network := hubloov1.ApiErrorKind_API_ERROR_KIND_NETWORK
	var retries []*hubloov1.ApiRetry
	for _, a := range activities(updates) {
		retries = append(retries, a.GetRetry())
	}
	at := func(delay time.Duration) *timestamppb.Timestamp { return timestamppb.New(epoch.Add(delay)) }
	assert.Equal(t, []*hubloov1.ApiRetry{
		{Attempt: 1, MaxRetries: 10, Kind: network, RetryTime: at(500 * time.Millisecond)},
		{Attempt: 2, MaxRetries: 10, Kind: network, RetryTime: at(time.Second)},
		{Attempt: 3, MaxRetries: 10, Kind: network, RetryTime: at(2 * time.Second)},
		nil,
	}, retries)
	assert.Equal(t, idle, activities(updates)[3].GetPhase())
	items := upserts(updates)
	require.Len(t, items, 2)
	assert.Equal(t, &hubloov1.Notice{
		Kind: hubloov1.NoticeKind_NOTICE_KIND_API_ERROR, ApiError: network, Code: "NETWORK",
	}, items[0].GetNotice())
	assert.True(t, items[1].GetTurnEnded().GetError())
	for _, item := range items {
		assert.Nil(t, item.GetAgentText(), "the text of the failure stays out of the conversation")
	}
	assert.Equal(t, []hubloov1.SessionState{waiting}, states(updates))
}

func TestTheModelAnsweringEndsTheRetry(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"system","subtype":"api_retry","attempt":1,"max_retries":10,"error_status":529,"error":"overloaded"}`))

	updates := feed(t, tr, "thinking.jsonl")

	acts := activities(updates)
	require.NotEmpty(t, acts)
	assert.Nil(t, acts[0].GetRetry())
}

func TestARetryBeforeAnythingElseStartsTheTurn(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.started()

	updates := tr.event(agentEvent(`{"type":"system","subtype":"api_retry","attempt":1,"max_retries":10,"error_status":null,"error":"unknown"}`))

	assert.Equal(t, []hubloov1.SessionState{working}, states(updates))
	acts := activities(updates)
	require.Len(t, acts, 1)
	assert.Equal(t, &hubloov1.ApiRetry{Attempt: 1, MaxRetries: 10, Kind: hubloov1.ApiErrorKind_API_ERROR_KIND_NETWORK}, acts[0].GetRetry())
}

func TestARetryTellsWhenItComesAndWhatTheAPIAnswered(t *testing.T) {
	tr, c := busy(t)
	c.advance(time.Minute)

	updates := tr.event(agentEvent(`{"type":"system","subtype":"api_retry","attempt":4,"max_retries":10,"retry_delay_ms":8200,"error_status":529,"error":"overloaded"}`))

	acts := activities(updates)
	require.Len(t, acts, 1)
	assert.Equal(t, &hubloov1.ApiRetry{
		Attempt: 4, MaxRetries: 10, Kind: hubloov1.ApiErrorKind_API_ERROR_KIND_OVERLOADED,
		RetryTime: timestamppb.New(epoch.Add(time.Minute + 8200*time.Millisecond)), HttpStatus: 529,
	}, acts[0].GetRetry())
}

func TestARetryOfASilentAPITellsHowLongTheCallWaited(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"system","subtype":"api_retry","attempt":1,"max_retries":1,"retry_delay_ms":0,"error_status":null,"error":"unknown","no_response":{"waited_ms":30000,"retry_wait_ms":60000}}`))

	acts := activities(updates)
	require.Len(t, acts, 1)
	assert.Equal(t, &hubloov1.ApiRetry{
		Attempt: 1, MaxRetries: 1, Kind: hubloov1.ApiErrorKind_API_ERROR_KIND_NETWORK,
		RetryTime: timestamppb.New(epoch), NoResponseAfter: durationpb.New(30 * time.Second),
	}, acts[0].GetRetry())
}

func TestARetryWithAStatusOutOfRangeLeavesItOut(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"system","subtype":"api_retry","attempt":1,"max_retries":10,"retry_delay_ms":-5,"error_status":4294967296,"error":"server_error"}`))

	acts := activities(updates)
	require.Len(t, acts, 1)
	assert.Zero(t, acts[0].GetRetry().GetHttpStatus())
	assert.Nil(t, acts[0].GetRetry().GetRetryTime(), "a negative delay says nothing of when")
}

func TestARetryWithWaitsOutOfRangeLeavesThemOut(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"system","subtype":"api_retry","attempt":1,"max_retries":10,"retry_delay_ms":9223372036854775807,"error_status":null,"error":"unknown","no_response":{"waited_ms":9223372036854775807}}`))

	acts := activities(updates)
	require.Len(t, acts, 1)
	assert.Nil(t, acts[0].GetRetry().GetRetryTime())
	assert.Nil(t, acts[0].GetRetry().GetNoResponseAfter())
}

func TestARetryWithoutAttemptChangesNothing(t *testing.T) {
	tr, _ := busy(t)
	assert.Empty(t, activities(tr.event(agentEvent(`{"type":"system","subtype":"api_retry","attempt":0}`))))
}

// failing is the message the agent writes for a failure of the API it names.
func failing(name, text string) *runnerv1.Event {
	return agentEvent(`{"type":"assistant","error":"` + name + `","message":{"id":"m1","model":"<synthetic>","content":[{"type":"text","text":"` + text + `"}]}}`)
}

func TestAFailureTheAppCannotExplainKeepsTheTextOfTheAgent(t *testing.T) {
	for _, c := range []struct{ name, text string }{
		{"invalid_request", "API Error: 400 PDF too large"},
		{"unknown", "API Error: something odd"},
	} {
		tr, _ := busy(t)

		items := upserts(tr.event(failing(c.name, c.text)))

		require.Len(t, items, 1, c.name)
		assert.Equal(t, c.text, items[0].GetAgentText().GetText(), c.name)
	}
}

func TestEachFailureTheAppExplainsIsANoticeOfItsKind(t *testing.T) {
	for _, c := range []struct {
		name, text string
		want       hubloov1.ApiErrorKind
	}{
		{"invalid_request", "Prompt is too long", hubloov1.ApiErrorKind_API_ERROR_KIND_PROMPT_TOO_LONG},
		{"billing_error", "Credit balance is too low", hubloov1.ApiErrorKind_API_ERROR_KIND_BILLING},
		{"model_not_found", "There's an issue with the selected model", hubloov1.ApiErrorKind_API_ERROR_KIND_MODEL_NOT_FOUND},
		{"authentication_failed", "Invalid API key", hubloov1.ApiErrorKind_API_ERROR_KIND_AUTHENTICATION},
		{"overloaded", "API Error: 529", hubloov1.ApiErrorKind_API_ERROR_KIND_OVERLOADED},
		{"server_error", "API Error: 500", hubloov1.ApiErrorKind_API_ERROR_KIND_SERVER},
	} {
		tr, _ := busy(t)

		items := upserts(tr.event(failing(c.name, c.text)))

		require.Len(t, items, 1, c.name)
		assert.Equal(t, c.want, items[0].GetNotice().GetApiError(), c.name)
		assert.Nil(t, items[0].GetAgentText(), c.name)
	}
}

func TestAServerErrorAfterCallsThatCouldNotReachTheAPIIsTheNetwork(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"system","subtype":"api_retry","attempt":1,"max_retries":10,"error_status":null,"error":"unknown"}`))

	items := upserts(tr.event(failing("server_error", "API Error: 500")))

	require.Len(t, items, 1)
	assert.Equal(t, hubloov1.ApiErrorKind_API_ERROR_KIND_NETWORK, items[0].GetNotice().GetApiError())
	assert.Equal(t, "NETWORK", items[0].GetNotice().GetCode())
}

func TestAServerErrorWhoseTextSaysNoResponseCameIsTheNetworkWithoutRetries(t *testing.T) {
	for _, text := range []string{
		"API Error: Unable to connect to API (ConnectionRefused)",
		"API Error: Connection refused — a firewall or proxy may be blocking it (ECONNREFUSED)",
		"API Error: Can't reach the API server — check your internet or DNS (ENOTFOUND)",
		"API Error: No internet route — check your connection or VPN (ENETUNREACH)",
		"API Error: Connection dropped (ECONNRESET)",
		"API Error: Connection to the API was lost (ECONNRESET). This is usually temporary — try again.",
		"API Error: Request timed out.",
	} {
		tr, _ := busy(t)

		items := upserts(tr.event(failing("server_error", text)))

		require.Len(t, items, 1, text)
		assert.Equal(t, hubloov1.ApiErrorKind_API_ERROR_KIND_NETWORK, items[0].GetNotice().GetApiError(), text)
		assert.Equal(t, "NETWORK", items[0].GetNotice().GetCode(), text)
	}
}

func TestAServerErrorWhoseTextSaysNothingOfTheConnectionStaysAServerError(t *testing.T) {
	for _, text := range []string{"API Error: 500 Internal server error", "Unable to connect to API"} {
		tr, _ := busy(t)

		items := upserts(tr.event(failing("server_error", text)))

		require.Len(t, items, 1, text)
		assert.Equal(t, hubloov1.ApiErrorKind_API_ERROR_KIND_SERVER, items[0].GetNotice().GetApiError(), text)
		assert.Equal(t, "SERVER_ERROR", items[0].GetNotice().GetCode(), text)
	}
}

func TestARetryThatWentThroughQualifiesNoLaterFailure(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"system","subtype":"api_retry","attempt":1,"max_retries":10,"error_status":null,"error":"unknown"}`))
	tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_start","message":{"id":"m0"}}}`))

	items := upserts(tr.event(failing("unknown", "API Error: something odd")))

	require.Len(t, items, 1)
	assert.Equal(t, "API Error: something odd", items[0].GetAgentText().GetText())
}

func TestAFailureNamedByTheAgentKeepsItsKind(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"system","subtype":"api_retry","attempt":1,"max_retries":10,"error_status":null,"error":"unknown"}`))

	updates := tr.event(agentEvent(`{"type":"assistant","error":"rate_limit","message":{"id":"m1","content":[{"type":"text","text":"API Error: 429"}]}}`))

	items := upserts(updates)
	require.Len(t, items, 1)
	assert.Equal(t, hubloov1.ApiErrorKind_API_ERROR_KIND_RATE_LIMIT, items[0].GetNotice().GetApiError())
	assert.Equal(t, "RATE_LIMIT", items[0].GetNotice().GetCode())
}

func TestATextCutAtTheLimitOfOutputStaysAText(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"assistant","error":"max_output_tokens","message":{"id":"m1","content":[{"type":"text","text":"Half an answer"}]}}`))

	items := upserts(updates)
	require.Len(t, items, 1)
	assert.Equal(t, "Half an answer", items[0].GetAgentText().GetText())
}

func TestAnErrorOfAnotherShapeIsNoFailureOfTheAPI(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"assistant","error":{"message":"odd"},"message":{"id":"m1","content":[{"type":"text","text":"Fine"}]}}`))

	assert.Equal(t, "Fine", upserts(updates)[0].GetAgentText().GetText())
}

func TestTheKindOfAFailureOfTheAPI(t *testing.T) {
	status := func(code int) *int { return &code }
	for _, c := range []struct {
		name   string
		status *int
		want   hubloov1.ApiErrorKind
	}{
		{"authentication_failed", status(401), hubloov1.ApiErrorKind_API_ERROR_KIND_AUTHENTICATION},
		{"unknown", nil, hubloov1.ApiErrorKind_API_ERROR_KIND_NETWORK},
		{"unknown", status(403), hubloov1.ApiErrorKind_API_ERROR_KIND_AUTHENTICATION},
		{"unknown", status(429), hubloov1.ApiErrorKind_API_ERROR_KIND_RATE_LIMIT},
		{"unknown", status(529), hubloov1.ApiErrorKind_API_ERROR_KIND_OVERLOADED},
		{"unknown", status(502), hubloov1.ApiErrorKind_API_ERROR_KIND_SERVER},
		{"invalid_request", status(400), hubloov1.ApiErrorKind_API_ERROR_KIND_UNSPECIFIED},
	} {
		assert.Equal(t, c.want, apiErrorKind(c.name, c.status), "%s %v", c.name, c.status)
	}
}

func TestTheCodeOfAFailureOfTheAPIIsAShortIdentifier(t *testing.T) {
	assert.Equal(t, "OVERLOADED", apiErrorCode("overloaded"))
	assert.Empty(t, apiErrorCode(""))
	assert.Empty(t, apiErrorCode("Connection refused"))
	assert.Empty(t, apiErrorCode(strings.Repeat("a", 41)))
}

// taken returns the items the updates say the agent took, in order.
func taken(updates []executor.Update) []string {
	var ids []string
	for _, u := range ofType[executor.Taken](updates) {
		ids = append(ids, u.ItemIDs...)
	}
	return ids
}

func TestAMessageIsTakenOnceTheAgentStampsIt(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.started()
	tr.userSent("c1", "c1", "Fix the login")

	assert.Empty(t, taken(tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_start","message":{"id":"m"}},"user_message_uuid":"other"}`))))
	updates := tr.event(agentEvent(`{"type":"assistant","message":{"id":"m","content":[]},"user_message_uuid":"c1"}`))

	assert.Equal(t, []string{"itm_1"}, taken(updates))
	assert.Empty(t, upserts(updates), "the item of the message is not written again")
	assert.Empty(t, taken(tr.event(agentEvent(`{"type":"assistant","message":{"id":"m","content":[]},"user_message_uuid":"c1"}`))),
		"a message is taken once")
	assert.Empty(t, taken(tr.event(agentEvent(`{"type":"result","subtype":"success","is_error":false}`))))
}

func TestAMessageQueuedIsTakenAsItLeavesTheQueue(t *testing.T) {
	tr, _ := busy(t)
	tr.userSent("c2", "c2", "And logout too")

	updates := tr.event(agentEvent(`{"type":"assistant","message":{"id":"m2","content":[]},"user_message_uuids":["c2"]}`))

	assert.Empty(t, taken(updates))
	items := upserts(updates)
	require.Len(t, items, 1)
	assert.False(t, items[0].GetUserMessage().GetQueued())
	assert.False(t, items[0].GetUserMessage().GetUnacknowledged())
}

func TestAMessageTheAgentTakesDuringItsTurnLeavesTheQueueAtOnce(t *testing.T) {
	tr, _ := busy(t)
	tr.userSent("c2", "c2", "Stop, stop everything")

	assert.Empty(t, upserts(tr.event(agentEvent(`{"type":"command_lifecycle","command_uuid":"c2","state":"queued"}`))))
	updates := tr.event(agentEvent(`{"type":"command_lifecycle","command_uuid":"c2","state":"started"}`))

	items := upserts(updates)
	require.Len(t, items, 1, "the agent took it in between two steps, before it answers")
	assert.False(t, items[0].GetUserMessage().GetQueued())
	assert.True(t, items[0].GetUserMessage().GetUnacknowledged(), "kept by the agent once it answers")
	assert.Empty(t, upserts(tr.event(agentEvent(`{"type":"command_lifecycle","command_uuid":"c2","state":"completed"}`))))
	assert.Equal(t, []string{"itm_1", "itm_2"},
		taken(tr.event(agentEvent(`{"type":"result","subtype":"success","is_error":false,"user_message_uuids":["c1","c2"]}`))),
		"the turn kept both")
}

func TestAMessageTheAgentPutsBackWaitsAgainUntilItsOwnTurn(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"command_lifecycle","command_uuid":"c1","state":"started"}`))
	tr.userSent("c2", "c2", "and this")
	tr.event(agentEvent(`{"type":"command_lifecycle","command_uuid":"c2","state":"queued"}`))
	tr.event(agentEvent(`{"type":"command_lifecycle","command_uuid":"c2","state":"started"}`))

	// A stop crossed the agent taking c2 into the turn: it puts c2 back at the head of its queue.
	items := upserts(tr.event(agentEvent(`{"type":"command_lifecycle","command_uuid":"c2","state":"queued"}`)))

	require.Len(t, items, 1)
	assert.True(t, items[0].GetUserMessage().GetQueued(), "it waits again")
	assert.Empty(t, upserts(tr.event(agentEvent(`{"type":"command_lifecycle","command_uuid":"c1","state":"queued"}`))),
		"a message that opened its turn is never put back")
	tr.event(agentEvent(`{"type":"result","subtype":"error_during_execution","is_error":true,"user_message_uuids":["c1"]}`))
	items = upserts(tr.event(agentEvent(`{"type":"command_lifecycle","command_uuid":"c2","state":"started"}`)))
	require.Len(t, items, 1)
	assert.False(t, items[0].GetUserMessage().GetQueued(), "its own turn takes it")
	assert.Equal(t, []string{"itm_2"},
		taken(tr.event(agentEvent(`{"type":"result","subtype":"success","is_error":false,"user_message_uuids":["c2"]}`))))
}

func TestAMessageTheAgentLetGoIsWithdrawnOrGivenAgain(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"command_lifecycle","command_uuid":"c1","state":"started"}`))
	preview := &hubloov1.ImagePreview{MediaType: "image/png", Data: []byte("p")}
	tr.userSent("c2", "c2", "never mind")
	tr.userSent("c3", "c3", "and this", preview)
	dropped := func(id string, withdrawn bool) []executor.Update {
		return tr.event(&runnerv1.Event{Event: &runnerv1.Event_MessageDropped{
			MessageDropped: &runnerv1.MessageDropped{MessageId: id, Withdrawn: withdrawn},
		}})
	}

	assert.Equal(t, []executor.Withdrawn{{ClientMessageID: "c2", ItemID: "itm_2"}},
		ofType[executor.Withdrawn](dropped("c2", true)))
	untaken := ofType[executor.Untaken](dropped("c3", false))
	require.Len(t, untaken, 1)
	assert.Equal(t, "c3", untaken[0].ClientMessageID)
	assert.Equal(t, "itm_3", untaken[0].ItemID)
	assert.Equal(t, "and this", untaken[0].Text)
	assert.Equal(t, []*hubloov1.ImagePreview{preview}, untaken[0].Images)
	assert.Empty(t, dropped("c1", false), "a message the agent took leaves no queue")
	assert.False(t, tr.knows("c3"), "a message let go may be given again")
}

func TestATurnWhoseMessageLeftBeforeTheAgentTookItEnds(t *testing.T) {
	for _, withdrawn := range []bool{false, true} {
		tr, _ := busy(t)
		tr.userSent("c2", "c2", "and this")

		updates := tr.event(&runnerv1.Event{Event: &runnerv1.Event_MessageDropped{
			MessageDropped: &runnerv1.MessageDropped{MessageId: "c1", Withdrawn: withdrawn},
		}})

		if withdrawn {
			assert.Equal(t, []executor.Withdrawn{{ClientMessageID: "c1", ItemID: "itm_1"}}, ofType[executor.Withdrawn](updates))
		} else {
			untaken := ofType[executor.Untaken](updates)
			require.Len(t, untaken, 1)
			assert.Equal(t, "c1", untaken[0].ClientMessageID)
			assert.Equal(t, "itm_1", untaken[0].ItemID)
		}
		assert.Equal(t, []hubloov1.SessionState{waiting}, states(updates), "no result ends the turn it opened")
		assert.False(t, tr.knows("c1"))
		assert.True(t, tr.knows("c2"), "the message queued behind it still waits")
	}
}

func TestATurnWhoseMessageTheAgentTookEndsWithItsResult(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_start","message":{"id":"m"}}}`))

	updates := tr.event(&runnerv1.Event{Event: &runnerv1.Event_MessageDropped{
		MessageDropped: &runnerv1.MessageDropped{MessageId: "c1"},
	}})

	assert.Empty(t, updates, "the agent answers it: it left no queue")
}

func TestTheEndOfATurnTakesTheMessagesItWasGiven(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.started()
	tr.userSent("c1", "c1", "Fix the login")
	tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_start","message":{"id":"m"}},"user_message_uuid":"other"}`))
	tr.userSent("c2", "c2", "And logout too")

	updates := tr.event(agentEvent(`{"type":"result","subtype":"error_during_execution","is_error":true}`))

	assert.Equal(t, []string{"itm_1"}, taken(updates), "a message still queued is not taken")
}

func TestAnAgentThatDoesNotStampTakesTheMessagesOnceItAnswers(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.started()
	tr.userSent("c1", "c1", "Fix the login")

	first := tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_start","message":{"id":"m"}}}`))
	second := tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_stop"}}`))

	assert.Equal(t, []string{"itm_1"}, taken(first))
	assert.Empty(t, taken(second))
}

func TestAConversationClaudeCodeCannotFindFailsTheRunForThatReason(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{
		Reason: "failed", Error: "Claude Code process exited with code 1: No conversation found with session ID: 9d3c",
	}}})

	exited := ofType[executor.Exited](updates)
	require.Len(t, exited, 1)
	require.ErrorIs(t, exited[0].Cause, executor.ErrConversationNotFound)
	stopped, _ := busy(t)
	stopped.stop()
	assert.NoError(t, ofType[executor.Exited](stopped.event(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{
		Reason: "failed", Error: "No conversation found with session ID: 9d3c",
	}}}))[0].Cause, "a run the service stopped ends as stopped")
}

func TestARequestToGoOnOpensATurnTheConversationShowsNoMessageFor(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.started()

	opened := tr.continued("k1")
	queued := upserts(tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_start","message":{"id":"m"}}}`)))
	sent, _ := tr.userSent("c2", "c2", "And logout too")
	stamped := tr.event(agentEvent(`{"type":"assistant","message":{"id":"m","content":[]},"user_message_uuid":"k1"}`))
	ended := tr.event(agentEvent(`{"type":"result","subtype":"success","is_error":false,"user_message_uuids":["k1"]}`))

	assert.Equal(t, []hubloov1.SessionState{working}, states(opened))
	assert.Empty(t, upserts(opened))
	assert.Empty(t, queued)
	items := upserts(sent)
	require.Len(t, items, 1)
	assert.True(t, items[0].GetUserMessage().GetQueued(), "a message given behind it waits for the turn it opened")
	assert.Empty(t, taken(stamped))
	assert.Empty(t, upserts(stamped))
	assert.Empty(t, taken(ended), "the message queued is not taken by the turn the request opened")
	assert.Len(t, ofType[executor.TurnEnded](ended), 1)
	assert.Equal(t, []hubloov1.SessionState{waiting}, states(ended))
}

func TestARequestToGoOnGivenWhileTheAgentWorksWaitsInItsQueue(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.continued("k2")

	assert.Empty(t, states(updates))
	assert.Empty(t, upserts(updates))
}

func TestATurnARequestToGoOnOpenedEndsWhenTheAgentLetsItGo(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.started()
	tr.continued("k1")

	updates := tr.event(&runnerv1.Event{Event: &runnerv1.Event_MessageDropped{
		MessageDropped: &runnerv1.MessageDropped{MessageId: "k1"},
	}})

	assert.Empty(t, upserts(updates))
	assert.Empty(t, ofType[executor.Untaken](updates))
	assert.Equal(t, []hubloov1.SessionState{waiting}, states(updates), "no result ends the turn it opened")
}

func TestARequestToGoOnTheAgentLetsGoOnceItAnsweredChangesNothing(t *testing.T) {
	tr, _ := newTestTranslator()
	tr.started()
	tr.continued("k1")
	tr.event(agentEvent(`{"type":"stream_event","event":{"type":"message_start","message":{"id":"m"}}}`))

	updates := tr.event(&runnerv1.Event{Event: &runnerv1.Event_MessageDropped{
		MessageDropped: &runnerv1.MessageDropped{MessageId: "k1"},
	}})

	assert.Empty(t, updates)
}
