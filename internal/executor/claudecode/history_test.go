package claudecode_test

import (
	"bytes"
	"encoding/base64"
	"fmt"
	"image"
	"image/png"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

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

	items := claudecode.NewHistoryTranslator().Translate("ses_1", []history.Entry{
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
	translator := claudecode.NewHistoryTranslator()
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
	assert.Equal(t, claudecode.Kind, claudecode.NewHistoryTranslator().Kind())
}

func TestTranslateCompletesACallOfAnEarlierBatch(t *testing.T) {
	translator := claudecode.NewHistoryTranslator()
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
	translator := claudecode.NewHistoryTranslator()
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
	translator := claudecode.NewHistoryTranslator()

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
