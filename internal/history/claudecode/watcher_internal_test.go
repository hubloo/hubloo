package claudecode

import (
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/internal/history"
)

func TestHoldHoldsANewConversationBackForOneLook(t *testing.T) {
	there := func(string) bool { return true }

	first, held := hold(map[string]bool{}, found{created: []string{"/p/b.jsonl"}, appended: []string{"/p/a.jsonl"}}, there)
	second, held := hold(held, found{appended: []string{"/p/b.jsonl"}}, there)
	third, _ := hold(held, found{}, there)

	assert.Equal(t, []history.Change{{Kind: history.ChangeAppended, ConversationID: "a", Path: "/p/a.jsonl"}}, first)
	assert.Equal(t, []history.Change{{Kind: history.ChangeCreated, ConversationID: "b", Path: "/p/b.jsonl"}}, second,
		"grown while held back, it is reported created once")
	assert.Empty(t, third)
}

func TestHoldForgetsANewConversationGoneBeforeTheNextLook(t *testing.T) {
	gone := func(string) bool { return false }

	_, held := hold(map[string]bool{}, found{created: []string{"/p/b.jsonl"}}, gone)
	missing, held := hold(held, found{}, gone)
	back, _ := hold(held, found{created: []string{"/p/b.jsonl"}}, gone)

	assert.Empty(t, missing)
	assert.Empty(t, back, "seen again after a gap, it is held back once more")
}

func TestHoldReportsInTheOrderOfThePaths(t *testing.T) {
	changes, _ := hold(map[string]bool{"/p/b.jsonl": true}, found{appended: []string{"/p/a.jsonl", "/p/c.jsonl"}},
		func(string) bool { return true })

	assert.Equal(t, []string{"/p/a.jsonl", "/p/b.jsonl", "/p/c.jsonl"},
		[]string{changes[0].Path, changes[1].Path, changes[2].Path})
}

func TestPaceSlowsDownWhileNothingIsWritten(t *testing.T) {
	now := time.Now()
	w := NewWatcherWithOptions(Options{
		Dir: t.TempDir(), Interval: time.Second, IdleInterval: 5 * time.Second, LiveWindow: 10 * time.Second,
		Now: func() time.Time { return now },
	}, zerolog.Nop()).(*watcher)
	quiet := &scanner{latest: now.Add(-time.Minute)}
	written := &scanner{latest: now.Add(-time.Second)}

	assert.Equal(t, 5*time.Second, w.pace(quiet, nil, false))
	assert.Equal(t, time.Second, w.pace(written, nil, false), "a conversation is being written")
	assert.Equal(t, time.Second, w.pace(quiet, map[string]bool{"/p/a.jsonl": true}, false), "a new one waits for the next look")
	assert.Equal(t, time.Second, w.pace(quiet, nil, true), "the last look found something")
}

func TestIdleIntervalIsNeverShorterThanTheInterval(t *testing.T) {
	opts := Options{Interval: time.Minute, IdleInterval: time.Second}.withDefaults()

	assert.Equal(t, time.Minute, opts.IdleInterval)
}
