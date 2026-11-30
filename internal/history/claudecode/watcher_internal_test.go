package claudecode

import (
	"testing"

	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/internal/history"
)

func TestLookHoldsANewConversationBackForOneLook(t *testing.T) {
	old := convFiles{main: fileState{size: 1}}
	grown := convFiles{main: fileState{size: 2}}
	fresh := convFiles{main: fileState{size: 5}}

	first, known, held := look(map[string]convFiles{"/p/a.jsonl": old},
		map[string]bool{}, map[string]convFiles{"/p/a.jsonl": grown, "/p/b.jsonl": fresh})
	second, known, held := look(known, held, map[string]convFiles{"/p/a.jsonl": grown, "/p/b.jsonl": fresh})
	third, _, _ := look(known, held, map[string]convFiles{"/p/a.jsonl": grown, "/p/b.jsonl": fresh})

	assert.Equal(t, []history.Change{{Kind: history.ChangeAppended, ConversationID: "a", Path: "/p/a.jsonl"}}, first)
	assert.Equal(t, []history.Change{{Kind: history.ChangeCreated, ConversationID: "b", Path: "/p/b.jsonl"}}, second)
	assert.Empty(t, third)
}

func TestLookForgetsANewConversationGoneBeforeTheNextLook(t *testing.T) {
	fresh := convFiles{main: fileState{size: 5}}

	_, known, held := look(map[string]convFiles{}, map[string]bool{}, map[string]convFiles{"/p/b.jsonl": fresh})
	gone, known, held := look(known, held, map[string]convFiles{})
	back, _, _ := look(known, held, map[string]convFiles{"/p/b.jsonl": fresh})

	assert.Empty(t, gone)
	assert.Empty(t, back, "seen again after a gap, it is held back once more")
}
