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
