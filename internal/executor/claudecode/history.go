package claudecode

import (
	"encoding/base64"
	"encoding/json"
	"maps"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/attachment"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
)

// newItemPrefix marks the identifiers the translator gives the items it creates while it
// translates the history, taken off before they are handed over: the storage gives the real ones.
const newItemPrefix = "new:"

// sidechain names the sub-agent of the entries of a sub-agent the history does not name. A
// sub-agent goes by the tool call that started it, as in the live runs; without one, by its
// identifier in the history, which the sub-agents of two workflows may share.
const sidechain = "sidechain"

// historyLine is the part of a line of the history of Claude Code the translation reads. Its
// assistant and user lines carry the same messages of the Messages API as the messages of the SDK.
type historyLine struct {
	Type             string            `json:"type"`
	UUID             string            `json:"uuid"`
	IsMeta           bool              `json:"isMeta"`
	IsCompactSummary bool              `json:"isCompactSummary"`
	Message          json.RawMessage   `json:"message"`
	ToolUseResult    json.RawMessage   `json:"toolUseResult"`
	Attachment       historyAttachment `json:"attachment"`
}

// historyAttachment is what an attachment line adds to the conversation; a queued command is a
// message the model takes in the middle of its turn.
type historyAttachment struct {
	Type   string          `json:"type"`
	Prompt json.RawMessage `json:"prompt"`
}

type historyTranslator struct {
	// hiddenTools are the names of the tools of hubloo, whose calls never show.
	hiddenTools map[string]bool
}

// NewHistoryTranslator returns the EntryTranslator of the history Claude Code keeps, which reuses
// the translation of the messages of the SDK: the same tool calls, results, plans and texts, and
// the calls of the tools of registry hidden, as in a live session.
func NewHistoryTranslator(registry agenttools.Registry) history.EntryTranslator {
	hidden, _ := agentToolNames(registry)
	return historyTranslator{hiddenTools: hidden}
}

func (historyTranslator) Kind() string { return Kind }

// Translate runs the entries through a translator of their own, which already knows the open tool
// calls, and keeps the last version of each item it upserts.
func (h historyTranslator) Translate(sessionID string, entries []history.Entry, open map[string]*hubloov1.Item) []*hubloov1.Item {
	var at time.Time
	created := 0
	newID := func() string {
		created++
		return newItemPrefix + strconv.Itoa(created)
	}
	// A history is never ticked: none of its calls stalls, whether it waits for the user or not.
	t := newTranslator(sessionID, func() time.Time { return at }, newID, 0, h.hiddenTools, nil)
	for toolUseID, item := range open {
		t.tools[toolUseID] = item
		// A call still running that started a sub-agent in the background names its agent in its
		// result, as the app reads it.
		if call := item.GetToolCall(); agentTools[call.GetName()] {
			if agentID := agentOf(call.GetOutput()); agentID != "" {
				t.launched[agentID] = toolUseID
			}
		}
	}
	for _, entry := range entries {
		at = entry.Timestamp
		var line historyLine
		if json.Unmarshal(entry.Raw, &line) != nil {
			continue
		}
		agent := ""
		if entry.Subagent {
			agent = firstOf(entry.ToolUseID, entry.AgentID, sidechain)
		}
		m := sdkMessage{
			Type: line.Type, UUID: line.UUID, ParentToolUseID: agent, Message: line.Message,
			ToolUseResult: line.ToolUseResult, IsCompactSummary: line.IsCompactSummary,
		}
		// The boundary of a compaction adds nothing: the summary after it adds the notice, so a
		// batch of entries cut between the two never shows the compaction twice.
		switch line.Type {
		case "assistant":
			t.assistant(&m)
		case "user":
			if text, images := line.prompt(); (text != "" || len(images) > 0) && agent == "" {
				item := t.newItem("")
				item.Content = &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{Text: text, Images: images}}
				t.upsert(item)
			}
			t.user(&m)
		}
		if end, ok := line.taskEnd(); ok {
			t.agentNotified(end)
		}
	}
	return collect(t, open)
}

// firstOf returns the first of values that is not empty.
func firstOf(values ...string) string {
	for _, value := range values {
		if value != "" {
			return value
		}
	}
	return ""
}

// collect returns the last version of each item the translator upserted, in the order they first
// appeared, and leaves in open the tool calls still running, the same records as those returned.
func collect(t *translator, open map[string]*hubloov1.Item) []*hubloov1.Item {
	var order []string
	last := map[string]*hubloov1.Item{}
	for _, update := range t.flush() {
		upserted, ok := update.(executor.ItemUpserted)
		if !ok {
			continue
		}
		item := upserted.Item
		if _, seen := last[item.GetId()]; !seen {
			order = append(order, item.GetId())
		}
		last[item.GetId()] = item
	}
	clear(open)
	for toolUseID, item := range t.tools {
		if item.GetToolCall().GetStatus() != hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING {
			continue
		}
		if newer, ok := last[item.GetId()]; ok {
			item = newer
		}
		open[toolUseID] = item
	}
	items := make([]*hubloov1.Item, 0, len(order))
	for _, id := range order {
		item := last[id]
		if item.GetContent() == nil {
			continue
		}
		if strings.HasPrefix(id, newItemPrefix) {
			item.Id = ""
		}
		items = append(items, item)
	}
	return items
}

// prompt returns what the user typed in the line and the previews of the images they gave with it:
// none for the context Claude Code injects (meta lines, the summary of a compaction, commands and
// their output, all wrapped in tags) or for a line that only carries the results of tools, whose
// images are the tools' own.
func (l historyLine) prompt() (string, []*hubloov1.ImagePreview) {
	if l.IsMeta || l.IsCompactSummary {
		return "", nil
	}
	var msg apiMessage
	if json.Unmarshal(l.Message, &msg) != nil {
		return "", nil
	}
	var text string
	var images []*hubloov1.ImagePreview
	if json.Unmarshal(msg.Content, &text) != nil {
		var parts []string
		for _, block := range msg.blocks() {
			switch block.Type {
			case "text":
				parts = append(parts, block.Text)
			case "image":
				if preview := previewOf(block.Source); preview != nil {
					images = append(images, preview)
				}
			}
		}
		text = strings.Join(parts, "\n")
	}
	text = strings.TrimSpace(text)
	if strings.HasPrefix(text, "<") {
		return "", nil
	}
	return text, images
}

// taskNotification opens the text of a line by which Claude Code tells the model that a task of the
// background ended. It writes one only for a task the agent did not wait for: the result of a call
// that waited says how it ended.
const taskNotification = "<task-notification>"

// taskEnd is the end of a task of the background as a notification tells it: the task, which for
// a sub-agent is its agent, the call it names and how the task ended.
type taskEnd struct {
	taskID, toolUseID, status string
}

// taskEnd returns the end of a task the line tells the model of, as the tags <task-id>,
// <tool-use-id> and <status> of the notification say it. The notification comes as a message of
// the user when it opens a turn, as a queued command when the model takes it in the middle of one.
func (l historyLine) taskEnd() (taskEnd, bool) {
	raw := l.Attachment.Prompt
	switch {
	case l.Type == "user":
		var msg apiMessage
		if json.Unmarshal(l.Message, &msg) != nil {
			return taskEnd{}, false
		}
		raw = msg.Content
	case l.Type != "attachment" || l.Attachment.Type != "queued_command":
		return taskEnd{}, false
	}
	var text string
	if json.Unmarshal(raw, &text) != nil {
		return taskEnd{}, false
	}
	text = strings.TrimSpace(text)
	if !strings.HasPrefix(text, taskNotification) {
		return taskEnd{}, false
	}
	end := taskEnd{taskID: tagged(text, "task-id"), toolUseID: tagged(text, "tool-use-id"), status: tagged(text, "status")}
	return end, end.status != "" && (end.taskID != "" || end.toolUseID != "")
}

// agentNotified ends, as a notification of the history says, the call still running that started
// a sub-agent in the background: the one of its agent, else the call it names when that one
// started a sub-agent. Claude Code writes a notification at the end of each run of a sub-agent the
// agent resumes with a message, and the history tells no resumption: the first end stands, however
// the import cuts the history into batches.
func (t *translator) agentNotified(end taskEnd) {
	item := t.launchedCall(end.taskID)
	if item == nil && slices.Contains(slices.Collect(maps.Values(t.launched)), end.toolUseID) {
		item = t.tools[end.toolUseID]
	}
	if item.GetToolCall().GetStatus() == hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING {
		t.endCall(item, end.status)
	}
}

// agentOf returns the agent the result of a call of the Agent tool names, as in
// "agentId: a45a20496a42c0c07 (…)"; empty when it names none.
func agentOf(output string) string {
	_, after, found := strings.Cut(output, "agentId: ")
	if !found {
		return ""
	}
	if end := strings.IndexFunc(after, func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsDigit(r) && r != '-' && r != '_'
	}); end >= 0 {
		return after[:end]
	}
	return after
}

// tagged returns what the first <tag> of text holds, empty when none.
func tagged(text, tag string) string {
	_, after, found := strings.Cut(text, "<"+tag+">")
	if !found {
		return ""
	}
	value, _, found := strings.Cut(after, "</"+tag+">")
	if !found {
		return ""
	}
	return strings.TrimSpace(value)
}

// previewOf returns the preview of the image of an image block, nil when the block does not hold
// one that makes a preview: the conversation shows what it can of the message.
func previewOf(raw json.RawMessage) *hubloov1.ImagePreview {
	var source imageSource
	if json.Unmarshal(raw, &source) != nil || source.Type != "base64" {
		return nil
	}
	data, err := base64.StdEncoding.DecodeString(source.Data)
	if err != nil {
		return nil
	}
	preview, err := attachment.Preview(source.MediaType, data)
	if err != nil {
		return nil
	}
	return preview
}
