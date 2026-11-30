package history_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/internal/history"
)

func TestTheLiveSetHoldsTheConversationsShownLive(t *testing.T) {
	live := history.NewLiveSet()
	a := history.LiveConversation{UserID: "usr_1", ID: "a", Path: "/a.jsonl"}
	b := history.LiveConversation{UserID: "usr_1", ID: "b", Path: "/b.jsonl"}

	live.Add(a)
	live.Add(a)
	live.Add(b)
	live.Remove(b)

	assert.Equal(t, []history.LiveConversation{a}, live.List())
}
