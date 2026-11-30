package historytest

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/history"
)

// SinkUnderTest is a Sink under the contract, empty, and what it announced.
type SinkUnderTest struct {
	Sink history.Sink
	// Resets counts the times the sink announced the items of the session of a conversation of a
	// user reset.
	Resets func(userID, id string) int
}

// NewSink builds the Sink under test.
type NewSink func(t *testing.T) SinkUnderTest

// SinkContract is the suite every Sink passes: what it keeps lets an importer that remembers
// nothing read on from where the last import stopped.
func SinkContract(t *testing.T, newSink NewSink) {
	t.Helper()
	conv := history.Conversation{ID: "a", Cwd: "/work/a", Title: "First", Size: 10, Path: "/history/-work-a/a.jsonl"}

	t.Run("knows nothing of a conversation never imported", func(t *testing.T) {
		sink := newSink(t).Sink

		_, found, err := sink.Imported(t.Context(), "usr_1", "a")

		require.NoError(t, err)
		assert.False(t, found)
	})

	t.Run("keeps the last cursor and description of each conversation", func(t *testing.T) {
		sink := newSink(t).Sink
		require.NoError(t, sink.ImportConversation(t.Context(), "usr_1", conv))
		require.NoError(t, sink.AppendEntries(t.Context(), "usr_1", conv, entries("1", "2"), history.Cursor{"": 2}))
		renamed := conv
		renamed.Title, renamed.Size = "Renamed", 12
		require.NoError(t, sink.AppendEntries(t.Context(), "usr_1", renamed, nil, history.Cursor{"": 3}))

		kept, found, err := sink.Imported(t.Context(), "usr_1", "a")
		require.NoError(t, err)
		_, otherUser, err := sink.Imported(t.Context(), "usr_2", "a")
		require.NoError(t, err)

		assert.True(t, found)
		assert.Equal(t, history.Imported{Cursor: history.Cursor{"": 3}, Path: "/history/-work-a/a.jsonl", Size: 12, Title: "Renamed"}, kept)
		assert.False(t, otherUser)
	})

	t.Run("forgets the cursor of a conversation imported again", func(t *testing.T) {
		sink := newSink(t).Sink
		require.NoError(t, sink.ImportConversation(t.Context(), "usr_1", conv))
		require.NoError(t, sink.AppendEntries(t.Context(), "usr_1", conv, entries("1"), history.Cursor{"": 1}))
		require.NoError(t, sink.ImportConversation(t.Context(), "usr_1", conv))

		kept, found, err := sink.Imported(t.Context(), "usr_1", "a")

		require.NoError(t, err)
		assert.True(t, found)
		assert.Empty(t, kept.Cursor)
	})

	t.Run("announces the items reset when the entries change", func(t *testing.T) {
		under := newSink(t)
		sink := under.Sink
		require.NoError(t, sink.ImportConversation(t.Context(), "usr_1", conv))
		imported := under.Resets("usr_1", "a")
		require.NoError(t, sink.AppendEntries(t.Context(), "usr_1", conv, entries("1"), history.Cursor{"": 1}))
		appended := under.Resets("usr_1", "a")
		require.NoError(t, sink.AppendEntries(t.Context(), "usr_1", conv, nil, history.Cursor{"": 2}))
		described := under.Resets("usr_1", "a")
		require.NoError(t, sink.ImportConversation(t.Context(), "usr_1", conv))

		assert.Equal(t, 1, imported)
		assert.Equal(t, 2, appended)
		assert.Equal(t, 2, described, "nothing to reload when only the cursor moved")
		assert.Equal(t, 3, under.Resets("usr_1", "a"), "importing again drops the entries")
		assert.Zero(t, under.Resets("usr_2", "a"))
	})
}
