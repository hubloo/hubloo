package history_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/internal/history"
)

func TestTheLiveSetHoldsTheConversationsShownLive(t *testing.T) {
	live := history.NewLiveSet()
	a := history.LiveConversation{UserID: "usr_1", ID: "a", Path: "/a.jsonl", SessionID: "ses_a"}
	b := history.LiveConversation{UserID: "usr_1", ID: "b", Path: "/b.jsonl", SessionID: "ses_b"}
	c := history.LiveConversation{UserID: "usr_2", ID: "c", Path: "/c.jsonl", SessionID: "ses_c"}

	live.Add(a)
	live.Add(a)
	live.Add(b)
	live.Add(c)
	live.Remove(b)
	live.Remove(c)

	assert.Equal(t, []history.LiveConversation{a}, live.List())
	assert.Equal(t, map[string]bool{"ses_a": true}, live.Sessions("usr_1"))
	assert.Empty(t, live.Sessions("usr_2"))
}

func TestForgetForgetsTheConversationOfTheUserWhateverSessionShowedIt(t *testing.T) {
	live := history.NewLiveSet()
	mine := history.LiveConversation{UserID: "usr_1", ID: "c", Path: "/c.jsonl", SessionID: "ses_c"}
	moved := history.LiveConversation{UserID: "usr_1", ID: "c", Path: "/moved/c.jsonl", SessionID: "ses_c"}
	other := history.LiveConversation{UserID: "usr_1", ID: "d", Path: "/d.jsonl", SessionID: "ses_d"}
	theirs := history.LiveConversation{UserID: "usr_2", ID: "c", Path: "/c.jsonl", SessionID: "ses_x"}
	for _, c := range []history.LiveConversation{mine, moved, other, theirs} {
		live.Add(c)
	}

	live.Forget("usr_1", "c")

	assert.ElementsMatch(t, []history.LiveConversation{other, theirs}, live.List())
}
