package claudecode_test

import (
	"bytes"
	"encoding/base64"
	"fmt"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/executor/claudecode"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
)

// pngOf returns, in base64, an opaque PNG of width by height.
func pngOf(t *testing.T, width, height int) string {
	t.Helper()
	img := image.NewGray(image.Rect(0, 0, width, height))
	var b bytes.Buffer
	require.NoError(t, png.Encode(&b, img))
	return base64.StdEncoding.EncodeToString(b.Bytes())
}

// imageBlock is an image block of a message of the user, its image in base64.
func imageBlock(mediaType, data string) string {
	return fmt.Sprintf(`{"type":"image","source":{"type":"base64","media_type":%q,"data":%q}}`, mediaType, data)
}

func TestTranslateKeepsAPreviewOfTheImagesTheUserGave(t *testing.T) {
	shot := pngOf(t, 800, 400)
	withText := `{"type":"user","uuid":"u1","message":{"role":"user","content":[` +
		`{"type":"text","text":"What is wrong in [Image #1]?"},` + imageBlock("image/png", shot) + `,` +
		imageBlock("image/png", "not base64!") + `,` + imageBlock("image/jpeg", shot) + `,` +
		`{"type":"image","source":{"type":"url","url":"https://example.com/a.png"}},` +
		`{"type":"image","source":"elsewhere"},{"type":"search_result","source":"https://example.com"}]}}`
	alone := `{"type":"user","uuid":"u2","message":{"role":"user","content":[` + imageBlock("image/png", shot) + `]}}`
	toolImage := `{"type":"user","uuid":"u3","message":{"role":"user","content":[{"type":"tool_result",` +
		`"tool_use_id":"toolu_9","content":[` + imageBlock("image/png", shot) + `]}]}}`
	fromAgent := subagent(line(3, alone), "agent-1")

	items := claudecode.NewHistoryTranslator(newTools(t)).Translate("ses_1", []history.Entry{
		line(0, withText), line(1, alone), line(2, toolImage), fromAgent,
	}, map[string]*hubloov1.Item{})

	require.Len(t, items, 2)
	first := items[0].GetUserMessage()
	assert.Equal(t, "What is wrong in [Image #1]?", first.GetText())
	require.Len(t, first.GetImages(), 1, "only the image that makes a preview is kept")
	assert.Equal(t, "image/jpeg", first.GetImages()[0].GetMediaType())
	assert.Equal(t, int32(800), first.GetImages()[0].GetWidth())
	assert.Equal(t, int32(400), first.GetImages()[0].GetHeight())
	second := items[1].GetUserMessage()
	assert.Empty(t, second.GetText())
	assert.Len(t, second.GetImages(), 1, "a message of images alone is a message")
}

var start = time.Date(2026, 11, 2, 9, 0, 0, 0, time.UTC)

// line returns the entry of a line of the history, written n seconds after start.
func line(n int, raw string) history.Entry {
	return history.Entry{Raw: []byte(raw), Timestamp: start.Add(time.Duration(n) * time.Second)}
}

func subagent(entry history.Entry, agentID string) history.Entry {
	entry.Subagent, entry.AgentID = true, agentID
	return entry
}

func started(entry history.Entry, toolUseID string) history.Entry {
	entry.ToolUseID = toolUseID
	return entry
}

const (
	prompt     = `{"type":"user","uuid":"u1","message":{"role":"user","content":"  Add the shipping fee  "}}`
	meta       = `{"type":"user","uuid":"u0","isMeta":true,"message":{"role":"user","content":"Caveat"}}`
	command    = `{"type":"user","uuid":"u2","message":{"role":"user","content":"<command-name>/model</command-name>"}}`
	summary    = `{"type":"user","uuid":"u3","isCompactSummary":true,"message":{"role":"user","content":"Summary"}}`
	blocks     = `{"type":"user","uuid":"u4","message":{"role":"user","content":[{"type":"text","text":"First"},{"type":"image"},{"type":"text","text":"Second"}]}}`
	text       = `{"type":"assistant","uuid":"a1","message":{"id":"msg_1","content":[{"type":"thinking","thinking":"hm"},{"type":"text","text":"I will read the cart."}]}}`
	readCall   = `{"type":"assistant","uuid":"a2","message":{"id":"msg_1","content":[{"type":"tool_use","id":"toolu_1","name":"Read","input":{"file_path":"/work/cart.go"}}]}}`
	readResult = `{"type":"user","uuid":"u5","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"package cart"}]},"toolUseResult":{"type":"text"}}`
	todo       = `{"type":"assistant","uuid":"a3","message":{"id":"msg_2","content":[{"type":"tool_use","id":"toolu_2","name":"TodoWrite","input":{"todos":[]}}]}}`
	failed     = `{"type":"user","uuid":"u6","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"no such file","is_error":true}]}}`
)

func TestTranslateTurnsTheHistoryIntoItems(t *testing.T) {
	translator := claudecode.NewHistoryTranslator(newTools(t))
	open := map[string]*hubloov1.Item{}

	items := translator.Translate("ses_1", []history.Entry{
		line(0, meta), line(1, command), line(2, prompt), line(3, summary), line(4, text),
		line(5, readCall), line(6, readResult), line(7, todo), line(8, blocks), line(9, `not json`),
		line(10, `{"type":"system","subtype":"turn_duration"}`),
	}, open)

	require.Len(t, items, 4)
	for _, item := range items {
		assert.Empty(t, item.GetId())
		assert.Equal(t, "ses_1", item.GetSessionId())
	}
	assert.Equal(t, "Add the shipping fee", items[0].GetUserMessage().GetText())
	assert.Equal(t, start.Add(2*time.Second), items[0].GetCreateTime().AsTime())
	assert.Equal(t, "I will read the cart.", items[1].GetAgentText().GetText())
	call := items[2].GetToolCall()
	assert.Equal(t, "Read", call.GetName())
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED, call.GetStatus())
	assert.Equal(t, "package cart", call.GetOutput())
	assert.Equal(t, start.Add(5*time.Second), items[2].GetCreateTime().AsTime())
	assert.Equal(t, "First\nSecond", items[3].GetUserMessage().GetText())
	assert.Empty(t, open)
}

func TestTheHistoryBecomesSessionsOfClaudeCode(t *testing.T) {
	assert.Equal(t, claudecode.Kind, claudecode.NewHistoryTranslator(newTools(t)).Kind())
}

func TestTranslateCompletesACallOfAnEarlierBatch(t *testing.T) {
	translator := claudecode.NewHistoryTranslator(newTools(t))
	open := map[string]*hubloov1.Item{}

	first := translator.Translate("ses_1", []history.Entry{line(0, readCall)}, open)
	require.Len(t, first, 1)
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING, first[0].GetToolCall().GetStatus())
	require.Contains(t, open, "toolu_1")
	assert.Same(t, first[0], open["toolu_1"])
	first[0].Id = "itm_1"

	second := translator.Translate("ses_1", []history.Entry{line(1, failed)}, open)

	require.Len(t, second, 1)
	assert.Equal(t, "itm_1", second[0].GetId())
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_FAILED, second[0].GetToolCall().GetStatus())
	assert.Equal(t, "no such file", second[0].GetToolCall().GetOutput())
	assert.Empty(t, open)
}

func TestTranslateKeepsTheCallsStillRunning(t *testing.T) {
	translator := claudecode.NewHistoryTranslator(newTools(t))
	running := &hubloov1.Item{
		Id: "itm_9", SessionId: "ses_1",
		Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
			ToolUseId: "toolu_9", Name: "Bash", Status: hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING,
		}},
	}
	open := map[string]*hubloov1.Item{"toolu_9": running}

	items := translator.Translate("ses_1", []history.Entry{line(0, prompt)}, open)

	require.Len(t, items, 1)
	assert.Equal(t, map[string]*hubloov1.Item{"toolu_9": running}, open)
}

func TestTranslateNamesTheSubagents(t *testing.T) {
	translator := claudecode.NewHistoryTranslator(newTools(t))

	items := translator.Translate("ses_1", []history.Entry{
		started(subagent(line(0, text), "agent-0"), "toolu_7"),
		subagent(line(0, prompt), "agent-1"),
		subagent(line(1, text), "agent-1"),
		subagent(line(2, readCall), ""),
		subagent(line(3, readResult), ""),
	}, map[string]*hubloov1.Item{})

	require.Len(t, items, 3)
	assert.Equal(t, "toolu_7", items[0].GetAgentId(), "as the live runs name it")
	assert.Equal(t, "agent-1", items[1].GetAgentId())
	assert.Equal(t, "I will read the cart.", items[1].GetAgentText().GetText())
	assert.Equal(t, "sidechain", items[2].GetAgentId())
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED, items[2].GetToolCall().GetStatus())
}

const (
	agentCall     = `{"type":"assistant","uuid":"a4","message":{"id":"msg_3","content":[{"type":"tool_use","id":"toolu_3","name":"Agent","input":{"description":"Review the routes","prompt":"Review them","run_in_background":true}}]}}`
	agentLaunched = `{"type":"user","uuid":"u7","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_3","content":[{"type":"text","text":"Async agent launched successfully.\nagentId: a1"}]}]},"toolUseResult":{"isAsync":true,"status":"async_launched","agentId":"a1","description":"Review the routes","prompt":"Review them","outputFile":"/tmp/a1.output"}}`
)

// agentNotified is the line of the history that tells the model how the sub-agent of toolu_3 ended.
func agentNotified(status string) string {
	return `{"type":"user","uuid":"u8","origin":{"kind":"task-notification"},"message":{"role":"user","content":` +
		`"<task-notification>\n<task-id>a1</task-id>\n<tool-use-id>toolu_3</tool-use-id>\n<output-file>/tmp/a1.output</output-file>\n<status>` +
		status + `</status>\n<summary>Agent \"Review the routes\" ended</summary>\n</task-notification>"}}`
}

func TestTranslateEndsABackgroundAgentOfAnEarlierBatchAsItsNotificationSays(t *testing.T) {
	translator := claudecode.NewHistoryTranslator(newTools(t))
	open := map[string]*hubloov1.Item{}

	first := translator.Translate("ses_1", []history.Entry{line(0, agentCall), line(1, agentLaunched)}, open)
	require.Len(t, first, 1)
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING, first[0].GetToolCall().GetStatus())
	assert.Contains(t, first[0].GetToolCall().GetOutput(), "agentId: a1")
	require.Contains(t, open, "toolu_3")
	first[0].Id = "itm_3"

	second := translator.Translate("ses_1", []history.Entry{line(2, agentNotified("failed"))}, open)

	require.Len(t, second, 1, "the notification is no message of the user")
	assert.Equal(t, "itm_3", second[0].GetId())
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_FAILED, second[0].GetToolCall().GetStatus())
	assert.Empty(t, open)
}

func TestTranslateEndsABackgroundAgentThatCompleted(t *testing.T) {
	translator := claudecode.NewHistoryTranslator(newTools(t))
	open := map[string]*hubloov1.Item{}

	items := translator.Translate("ses_1", []history.Entry{
		line(0, agentCall), line(1, agentLaunched), line(2, agentNotified("completed")),
	}, open)

	require.Len(t, items, 1)
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED, items[0].GetToolCall().GetStatus())
	assert.Empty(t, open)
}

func TestTranslateLeavesWhatANotificationDoesNotEndAsItIs(t *testing.T) {
	translator := claudecode.NewHistoryTranslator(newTools(t))
	open := map[string]*hubloov1.Item{}
	notices := []string{
		`{"type":"user","uuid":"u9","message":{"role":"user","content":"<task-notification>\n<task-id>a1</task-id>\n<tool-use-id>toolu_3</tool-use-id>\n<status>running</status>\n</task-notification>"}}`,
		`{"type":"user","uuid":"u10","message":{"role":"user","content":"<task-notification>\n<status>completed</status>\n</task-notification>"}}`,
		`{"type":"user","uuid":"u11","message":{"role":"user","content":"<task-notification>\n<task-id>b1</task-id>\n<tool-use-id>toolu_1</tool-use-id>\n<status>completed</status>\n</task-notification>"}}`,
	}
	entries := []history.Entry{line(0, agentCall), line(1, agentLaunched), line(2, readCall)}
	for i, notice := range notices {
		entries = append(entries, line(3+i, notice))
	}

	items := translator.Translate("ses_1", entries, open)

	require.Len(t, items, 2)
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING, items[0].GetToolCall().GetStatus())
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING, items[1].GetToolCall().GetStatus(),
		"only the call of a sub-agent launched in the background ends on a notification")
	assert.Len(t, open, 2)
}

func TestTranslateEndsABackgroundAgentTheNotificationNamesByItsAgent(t *testing.T) {
	// Once the agent sent the sub-agent a message, Claude Code names it by its agent alone, or by
	// the call that sent the message. The history tells no resumption: the first end stands,
	// however the import cuts its batches.
	byAgent := func(uuid, toolUseID, status string) history.Entry {
		return line(2, `{"type":"user","uuid":"`+uuid+`","message":{"role":"user","content":"<task-notification>\n<task-id>a1</task-id>\n`+
			toolUseID+`<status>`+status+`</status>\n</task-notification>"}}`)
	}
	ends := []history.Entry{byAgent("u12", "", "completed"), byAgent("u13", `<tool-use-id>toolu_send</tool-use-id>\n`, "failed")}
	for _, batches := range [][][]history.Entry{{ends}, {ends[:1], ends[1:]}} {
		translator := claudecode.NewHistoryTranslator(newTools(t))
		open := map[string]*hubloov1.Item{}
		first := translator.Translate("ses_1", []history.Entry{line(0, agentCall), line(1, agentLaunched)}, open)
		require.Len(t, first, 1)
		first[0].Id = "itm_3"

		calls := map[string]*hubloov1.ToolCall{}
		for _, batch := range batches {
			for _, item := range translator.Translate("ses_1", batch, open) {
				calls[item.GetId()] = item.GetToolCall()
			}
		}

		require.Contains(t, calls, "itm_3")
		assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED, calls["itm_3"].GetStatus(), "%d batches", len(batches))
		assert.Empty(t, open)
	}
}

func TestTranslateEndsABackgroundAgentTheModelHearsOfInATurn(t *testing.T) {
	translator := claudecode.NewHistoryTranslator(newTools(t))
	open := map[string]*hubloov1.Item{}
	queued := `{"type":"attachment","uuid":"x1","attachment":{"type":"queued_command","prompt":` +
		`"<task-notification>\n<task-id>a1</task-id>\n<tool-use-id>toolu_3</tool-use-id>\n<status>completed</status>\n</task-notification>"}}`
	other := `{"type":"attachment","uuid":"x2","attachment":{"type":"edited_text_file","prompt":` +
		`"<task-notification>\n<tool-use-id>toolu_3</tool-use-id>\n<status>failed</status>\n</task-notification>"}}`

	items := translator.Translate("ses_1", []history.Entry{
		line(0, agentCall), line(1, agentLaunched), line(2, other), line(3, queued),
	}, open)

	require.Len(t, items, 1)
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED, items[0].GetToolCall().GetStatus())
	assert.Empty(t, open)
}

func TestTranslateEndsABackgroundAgentTheNotificationNamesByItsCall(t *testing.T) {
	translator := claudecode.NewHistoryTranslator(newTools(t))
	notified := `{"type":"user","uuid":"u14","message":{"role":"user","content":"<task-notification>\n<tool-use-id>toolu_3</tool-use-id>\n<status>killed</status>\n</task-notification>"}}`

	items := translator.Translate("ses_1", []history.Entry{line(0, agentCall), line(1, agentLaunched), line(2, notified)},
		map[string]*hubloov1.Item{})

	require.Len(t, items, 1)
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_FAILED, items[0].GetToolCall().GetStatus())
}

// hublooTools is a registry of the tools of hubloo every session offers.
func hublooTools(t *testing.T) agenttools.Registry {
	t.Helper()
	registry, err := agenttools.NewRegistryOf(&tool{name: "set_title"}, &tool{name: "complete_session"})
	require.NoError(t, err)
	return registry
}

// fixtureEntries returns the entries of the history a fixture holds, one per line.
func fixtureEntries(t *testing.T, fixture string) []history.Entry {
	t.Helper()
	content, err := os.ReadFile(filepath.Join("testdata", fixture))
	require.NoError(t, err)
	var entries []history.Entry
	for raw := range strings.SplitSeq(strings.TrimSpace(string(content)), "\n") {
		entries = append(entries, line(len(entries), raw))
	}
	return entries
}

func TestTheHistoryHidesTheToolsOfHubloo(t *testing.T) {
	items := claudecode.NewHistoryTranslator(hublooTools(t)).Translate("ses_1", fixtureEntries(t, "hidden.jsonl"),
		map[string]*hubloov1.Item{})

	assert.Empty(t, items)
}

func TestTheHistoryHidesTheToolsOfTheTasks(t *testing.T) {
	registry, _ := taskTools(t)
	called := `{"type":"assistant","uuid":"a1","message":{"id":"m","role":"assistant","content":[` +
		`{"type":"tool_use","id":"toolu_W","name":"mcp__hubloo__write_intention","input":{}},` +
		`{"type":"tool_use","id":"toolu_O","name":"mcp__hubloo__other","input":{}}]}}`

	items := claudecode.NewHistoryTranslator(registry).Translate("ses_1", []history.Entry{line(0, called)},
		map[string]*hubloov1.Item{})

	require.Len(t, items, 1)
	assert.Equal(t, "toolu_O", items[0].GetToolCall().GetToolUseId())
}

func TestTheHistoryHidesTheSearchesOfTheToolsOfHubloo(t *testing.T) {
	items := claudecode.NewHistoryTranslator(hublooTools(t)).Translate("ses_1", fixtureEntries(t, "toolsearch.jsonl"),
		map[string]*hubloov1.Item{})

	var shown []string
	for _, item := range items {
		shown = append(shown, item.GetToolCall().GetToolUseId())
	}
	assert.Equal(t, []string{"toolu_01Mixed", "toolu_01Search", "toolu_01Other"}, shown)
}
