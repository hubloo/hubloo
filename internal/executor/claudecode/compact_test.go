package claudecode

import (
	"encoding/json"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
)

const compactedSummaryMessage = "This session is being continued from a previous conversation that ran out of context. " +
	"The summary below covers the earlier portion of the conversation.\n\n" +
	"<system-reminder>\n<tools-used-before-summary>Bash, Read</tools-used-before-summary>\n</system-reminder>\n" +
	"Summary:\n1. Primary Request: fix the login.\n2. Done: the redirect keeps next.\n\n" +
	"If you need specific details from before compaction (like exact code snippets, error messages, or content you " +
	"generated), read the full transcript at: /Users/someone/.claude/projects/-work-shop/0b9a6c1e.jsonl\n" +
	"Continue the conversation from where it left off without asking the user any further questions. Resume directly.\n\n" +
	"The messages after this summary are the most recent messages from before compaction, kept verbatim."

// compactTurn is what the agent says through a manual compaction asked with /compact.
var compactTurn = []string{
	`{"type":"system","subtype":"status","status":"compacting"}`,
	`{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"manual","pre_tokens":21000},"uuid":"b1","session_id":"s"}`,
	`{"type":"user","message":{"role":"user","content":` + jsonString(compactedSummaryMessage) + `},"parent_tool_use_id":null,"isSynthetic":true,"uuid":"u9","session_id":"s"}`,
	`{"type":"system","subtype":"status","status":null,"compact_result":"success"}`,
	`{"type":"result","subtype":"success","is_error":false,"duration_ms":9000,"usage":{"input_tokens":1,"output_tokens":1}}`,
}

func jsonString(text string) string {
	data, err := json.Marshal(text)
	if err != nil {
		panic(err)
	}
	return string(data)
}

// conversationThenCompact runs a first turn, then /compact, and returns the updates of each.
func conversationThenCompact(t *testing.T) (before, compact []executor.Update) {
	t.Helper()
	tr, _ := busy(t)
	before = append(before, tr.event(agentEvent(`{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"The redirect drops next."}]},"uuid":"a1"}`))...)
	before = append(before, tr.event(agentEvent(`{"type":"result","subtype":"success","is_error":false,"duration_ms":10,"usage":{"input_tokens":1,"output_tokens":1}}`))...)
	sent, ok := tr.userSent("c2", "c2", "/compact")
	require.True(t, ok)
	compact = append(compact, sent...)
	for _, line := range compactTurn {
		compact = append(compact, tr.event(agentEvent(line))...)
	}
	return before, compact
}

func TestACompactionAddsANoticeWithItsSummary(t *testing.T) {
	_, compact := conversationThenCompact(t)

	var notices []*hubloov1.Notice
	for _, item := range final(compact) {
		if notice := item.GetNotice(); notice != nil {
			notices = append(notices, notice)
		}
	}
	require.Len(t, notices, 1)
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_COMPACTED, notices[0].GetKind())
	assert.Equal(t, "1. Primary Request: fix the login.\n2. Done: the redirect keeps next.", notices[0].GetSummary())
}

func TestACompactionKeepsTheItemsBeforeIt(t *testing.T) {
	before, compact := conversationThenCompact(t)

	earlier := map[string]bool{}
	for _, item := range final(before) {
		earlier[item.GetId()] = true
	}
	for _, item := range upserts(compact) {
		if earlier[item.GetId()] {
			assert.NotNil(t, item.GetContent(), "item %s emptied", item.GetId())
		}
	}
	for _, item := range final(compact) {
		assert.NotNil(t, item.GetContent(), "item %s empty", item.GetId())
		assert.Empty(t, item.GetAgentText().GetText(), "the summary is no text of the agent")
		assert.NotEqual(t, compactedSummaryMessage, item.GetUserMessage().GetText(), "the summary is no message")
	}
}

func TestTheSummaryOfACompactionIsTheNoticeNotAMessage(t *testing.T) {
	tr, _ := busy(t)

	items := final(tr.event(agentEvent(`{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"auto","pre_tokens":1}}`)))
	items = append(items, final(tr.event(agentEvent(`{"type":"user","message":{"role":"user","content":[{"type":"text","text":`+jsonString(compactedSummaryMessage)+`}]}}`)))...)

	require.Len(t, items, 2)
	assert.Equal(t, items[0].GetId(), items[1].GetId())
	assert.NotEmpty(t, items[1].GetNotice().GetSummary())
}

func TestAMessageLikeASummaryOutOfACompactionIsLeftAlone(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"user","message":{"role":"user","content":` + jsonString(compactedSummaryMessage) + `}}`))

	assert.Empty(t, upserts(updates))
}

func TestCompactSummaryTakesTheSummaryOutOfItsWrapping(t *testing.T) {
	for name, tc := range map[string]struct {
		content string
		want    string
		ok      bool
	}{
		"with a summary heading": {content: jsonString(compactedSummaryMessage), want: "1. Primary Request: fix the login.\n2. Done: the redirect keeps next.", ok: true},
		"without a heading":      {content: jsonString(compactPreamble + " that ran out of context.\n\nThe login was fixed."), want: "The login was fixed.", ok: true},
		"the preamble alone":     {content: jsonString(compactPreamble + "."), want: "", ok: true},
		"a reminder left open":   {content: jsonString(compactPreamble + ".\n\nKept.\n<system-reminder>cut"), want: "Kept.", ok: true},
		"another message":        {content: jsonString("Fix the login"), ok: false},
		"blocks of tool results": {content: `[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]`, ok: false},
	} {
		t.Run(name, func(t *testing.T) {
			summary, ok := compactSummary(apiMessage{Content: json.RawMessage(tc.content)})

			assert.Equal(t, tc.ok, ok)
			assert.Equal(t, tc.want, summary)
		})
	}
}

func TestTheHistoryShowsACompactionAsANoticeAmongTheMessages(t *testing.T) {
	at := time.Date(2026, 11, 30, 10, 0, 0, 0, time.UTC)
	entry := func(raw string) history.Entry {
		return history.Entry{Raw: json.RawMessage(raw), Timestamp: at}
	}
	entries := []history.Entry{
		entry(`{"type":"user","uuid":"u1","message":{"role":"user","content":"Fix the login"}}`),
		entry(`{"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"text","text":"Done."}]}}`),
		entry(`{"type":"system","subtype":"compact_boundary","uuid":"b1","parentUuid":null,"compactMetadata":{"trigger":"manual","preTokens":100}}`),
		entry(`{"type":"user","uuid":"u2","isCompactSummary":true,"isVisibleInTranscriptOnly":true,"message":{"role":"user","content":` + jsonString(compactedSummaryMessage) + `}}`),
		entry(`{"type":"user","uuid":"u3","message":{"role":"user","content":"<command-name>/compact</command-name>"}}`),
		entry(`{"type":"user","uuid":"u4","message":{"role":"user","content":"Now the logout"}}`),
	}

	items := NewHistoryTranslator(noTools(t)).Translate(testSession, entries, map[string]*hubloov1.Item{})

	require.Len(t, items, 4)
	assert.Equal(t, "Fix the login", items[0].GetUserMessage().GetText())
	assert.Equal(t, "Done.", items[1].GetAgentText().GetText())
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_COMPACTED, items[2].GetNotice().GetKind())
	assert.Equal(t, "1. Primary Request: fix the login.\n2. Done: the redirect keeps next.", items[2].GetNotice().GetSummary())
	assert.Equal(t, "Now the logout", items[3].GetUserMessage().GetText())
}

func TestACompactionOfASubAgentIsLeftOut(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"system","subtype":"compact_boundary","parent_tool_use_id":"toolu_9","compact_metadata":{"trigger":"auto","pre_tokens":1}}`))

	assert.Empty(t, upserts(updates))
}

func TestCompactSummaryLeavesOutEachSentenceForTheAgent(t *testing.T) {
	for _, trailer := range []string{
		"\n\nIf you need specific details from before compaction, read the full transcript at: /tmp/x.jsonl",
		"\nContinue the conversation from where it left off without asking the user any further questions.",
		"\n\nThe messages after this summary are the most recent messages from before compaction.",
	} {
		summary, ok := compactSummary(apiMessage{Content: json.RawMessage(jsonString(compactPreamble + ".\n\nSummary:\nKept." + trailer))})

		assert.True(t, ok)
		assert.Equal(t, "Kept.", summary, trailer)
	}
}

func TestAnImportCutBetweenABoundaryAndItsSummaryShowsOneMark(t *testing.T) {
	at := time.Date(2026, 11, 30, 10, 0, 0, 0, time.UTC)
	entry := func(raw string) history.Entry {
		return history.Entry{Raw: json.RawMessage(raw), Timestamp: at}
	}
	translator := NewHistoryTranslator(noTools(t))

	first := translator.Translate(testSession, []history.Entry{
		entry(`{"type":"user","uuid":"u1","message":{"role":"user","content":"Fix the login"}}`),
		entry(`{"type":"system","subtype":"compact_boundary","uuid":"b1","parentUuid":null,"compactMetadata":{"trigger":"manual","preTokens":100}}`),
	}, map[string]*hubloov1.Item{})
	second := translator.Translate(testSession, []history.Entry{
		entry(`{"type":"user","uuid":"u2","isCompactSummary":true,"message":{"role":"user","content":` + jsonString(compactedSummaryMessage) + `}}`),
	}, map[string]*hubloov1.Item{})

	require.Len(t, first, 1)
	assert.Equal(t, "Fix the login", first[0].GetUserMessage().GetText())
	require.Len(t, second, 1)
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_COMPACTED, second[0].GetNotice().GetKind())
	assert.Equal(t, "1. Primary Request: fix the login.\n2. Done: the redirect keeps next.", second[0].GetNotice().GetSummary())
}

// compactingSince returns when each activity says the compaction began, zero for one that says none.
func compactingSince(updates []executor.Update) []time.Time {
	var out []time.Time
	for _, a := range activities(updates) {
		since := time.Time{}
		if a.GetCompactingSince() != nil {
			since = a.GetCompactingSince().AsTime()
		}
		out = append(out, since)
	}
	return out
}

func TestACompactionShowsOnTheActivityFromItsStartToItsEnd(t *testing.T) {
	tr, c := busy(t)
	c.advance(5 * time.Minute)
	began := c.now().UTC()

	started := tr.event(agentEvent(`{"type":"system","subtype":"status","status":"compacting"}`))
	c.advance(time.Minute)
	repeated := tr.event(agentEvent(`{"type":"system","subtype":"status","status":"compacting"}`))
	ended := tr.event(agentEvent(`{"type":"system","subtype":"status","status":null,"compact_result":"success"}`))

	assert.Equal(t, []time.Time{began}, compactingSince(started), "counted from its start, not from the start of the turn")
	assert.Equal(t, []hubloov1.ActivityPhase{sending}, phases(started), "an app that does not know compactions shows a phase it knows")
	assert.Empty(t, activities(repeated), "said again, it began when it first did")
	assert.Equal(t, []time.Time{{}}, compactingSince(ended))
}

func TestAnInterruptedCompactionLeavesTheActivity(t *testing.T) {
	tr, c := busy(t)
	tr.event(agentEvent(`{"type":"system","subtype":"status","status":"compacting"}`))

	aborted := tr.event(agentEvent(`{"type":"system","subtype":"status","status":null,"compact_result":"failed","compact_error":"API Error: Request was aborted."}`))
	tr.event(agentEvent(`{"type":"result","subtype":"success","is_error":false,"duration_ms":10,"usage":{"input_tokens":1,"output_tokens":1}}`))
	c.advance(time.Minute)
	next, ok := tr.userSent("c2", "c2", "So?")
	require.True(t, ok)
	again := c.now().UTC()
	restarted := tr.event(agentEvent(`{"type":"system","subtype":"status","status":"compacting"}`))

	assert.Equal(t, []time.Time{{}}, compactingSince(aborted))
	assert.Equal(t, []time.Time{{}}, compactingSince(next))
	assert.Equal(t, []time.Time{again}, compactingSince(restarted), "it starts over, and so does its time")
}

func TestATurnEndedDuringACompactionEndsIt(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"system","subtype":"status","status":"compacting"}`))

	ended := tr.event(agentEvent(`{"type":"system","subtype":"session_state_changed","state":"idle"}`))
	next, ok := tr.userSent("c2", "c2", "So?")
	require.True(t, ok)

	assert.Equal(t, []hubloov1.ActivityPhase{idle}, phases(ended))
	assert.Equal(t, []time.Time{{}}, compactingSince(ended))
	assert.Equal(t, []time.Time{{}}, compactingSince(next), "the next turn does not compact")
}
