package item_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
)

func TestSearchTextKeepsWhatTheUserReads(t *testing.T) {
	cases := map[string]struct {
		item *hubloov1.Item
		want string
	}{
		"user message": {
			&hubloov1.Item{Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{Text: "hello"}}},
			"hello",
		},
		"message of the service": {
			&hubloov1.Item{Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
				Text: "start", Sender: &hubloov1.MessageSender{Name: "Hubloo"},
			}}},
			"start",
		},
		"agent text": {
			&hubloov1.Item{Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "done"}}},
			"done",
		},
		"plan": {&hubloov1.Item{Content: &hubloov1.Item_Plan{Plan: &hubloov1.Plan{Text: "1. fix"}}}, "1. fix"},
		"tool call": {
			&hubloov1.Item{Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
				FilePath: "/app/main.go", Output: "secret output", InputJson: `{"x":1}`,
			}}},
			"/app/main.go",
		},
		"notice":     {&hubloov1.Item{Content: &hubloov1.Item_Notice{Notice: &hubloov1.Notice{Text: "resumed"}}}, ""},
		"turn ended": {&hubloov1.Item{Content: &hubloov1.Item_TurnEnded{TurnEnded: &hubloov1.TurnEnded{}}}, ""},
		"empty":      {&hubloov1.Item{}, ""},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			assert.Equal(t, c.want, item.SearchText(c.item))
		})
	}
}

func TestTouchedPathNamesTheFileOfAToolCall(t *testing.T) {
	call := func(name, input, filePath string) *hubloov1.Item {
		return &hubloov1.Item{Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
			Name: name, InputJson: input, FilePath: filePath,
		}}}
	}
	cases := map[string]struct {
		item *hubloov1.Item
		want string
	}{
		"read":               {call("Read", `{"file_path":"/app/cart.go","limit":20}`, ""), "/app/cart.go"},
		"write":              {call("Write", `{"file_path":"/app/new.go","content":"x"}`, "/app/new.go"), "/app/new.go"},
		"edit":               {call("Edit", `{"file_path":"/app/a.go","old_string":"a"}`, "/app/a.go"), "/app/a.go"},
		"multi edit":         {call("MultiEdit", `{"file_path":"/app/b.go","edits":[]}`, ""), "/app/b.go"},
		"notebook edit":      {call("NotebookEdit", `{"notebook_path":"/app/n.ipynb"}`, ""), "/app/n.ipynb"},
		"input cut":          {call("Edit", `{"file_path":"/app/a.go","old_str`, "/app/a.go"), "/app/a.go"},
		"read cut":           {call("Read", `{"file_pa`, ""), ""},
		"input without file": {call("Read", `{}`, ""), ""},
		"other tool":         {call("Grep", `{"file_path":"/app/x.go","pattern":"y"}`, ""), ""},
		"bash":               {call("Bash", `{"command":"cat /app/x.go"}`, ""), ""},
		"agent text": {
			&hubloov1.Item{Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "/app/x.go"}}}, "",
		},
		"empty": {&hubloov1.Item{}, ""},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			assert.Equal(t, c.want, item.TouchedPath(c.item))
		})
	}
}
