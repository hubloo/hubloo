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
	// Announced counts the times the sink announced the session of a conversation of a user.
	Announced func(userID, id string) int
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
	replace := func(conv history.Conversation, entries []history.Entry, cursor history.Cursor) history.Write {
		return history.Write{Conversation: conv, Replace: true, Entries: entries, Cursor: cursor, Last: true}
	}
	appendLast := func(conv history.Conversation, entries []history.Entry, cursor history.Cursor) history.Write {
		return history.Write{Conversation: conv, Entries: entries, Cursor: cursor, Last: true}
	}

	t.Run("knows nothing of a conversation never imported", func(t *testing.T) {
		sink := newSink(t).Sink

		_, found, err := sink.Imported(t.Context(), "usr_1", "a")

		require.NoError(t, err)
		assert.False(t, found)
	})

	t.Run("refuses to append to a conversation never imported", func(t *testing.T) {
		sink := newSink(t).Sink

		err := sink.Write(t.Context(), "usr_1", appendLast(conv, entries("1"), history.Cursor{"": 1}))

		require.ErrorIs(t, err, history.ErrNotImported)
	})

	t.Run("keeps the last cursor and description of each conversation", func(t *testing.T) {
		sink := newSink(t).Sink
		require.NoError(t, sink.Write(t.Context(), "usr_1", replace(conv, entries("1", "2"), history.Cursor{"": 2})))
		renamed := conv
		renamed.Title, renamed.Size = "Renamed", 12
		require.NoError(t, sink.Write(t.Context(), "usr_1", appendLast(renamed, nil, history.Cursor{"": 3})))

		kept, found, err := sink.Imported(t.Context(), "usr_1", "a")
		require.NoError(t, err)
		_, otherUser, err := sink.Imported(t.Context(), "usr_2", "a")
		require.NoError(t, err)

		assert.True(t, found)
		assert.Equal(t, history.Imported{Cursor: history.Cursor{"": 3}, Path: "/history/-work-a/a.jsonl", Size: 12, Title: "Renamed"}, kept)
		assert.False(t, otherUser)
	})

	t.Run("releases nothing of a conversation no other user holds", func(t *testing.T) {
		sink := newSink(t).Sink
		require.NoError(t, sink.Write(t.Context(), "usr_1", replace(conv, entries("1"), history.Cursor{"": 1})))

		require.NoError(t, sink.Release(t.Context(), "usr_1", "a"))
		require.NoError(t, sink.Release(t.Context(), "usr_1", "never"))

		kept, found, err := sink.Imported(t.Context(), "usr_1", "a")
		require.NoError(t, err)
		assert.True(t, found)
		assert.Equal(t, history.Cursor{"": 1}, kept.Cursor)
	})

	t.Run("forgets the cursor of a conversation imported again", func(t *testing.T) {
		sink := newSink(t).Sink
		require.NoError(t, sink.Write(t.Context(), "usr_1", replace(conv, entries("1"), history.Cursor{"": 1})))
		require.NoError(t, sink.Write(t.Context(), "usr_1", replace(conv, nil, nil)))

		kept, found, err := sink.Imported(t.Context(), "usr_1", "a")

		require.NoError(t, err)
		assert.True(t, found)
		assert.Empty(t, kept.Cursor)
	})

	t.Run("announces the session when a write creates it and once its import is through", func(t *testing.T) {
		under := newSink(t)
		sink := under.Sink
		first := conv
		first.Size = 0
		require.NoError(t, sink.Write(t.Context(), "usr_1", history.Write{
			Conversation: first, Replace: true, Entries: entries("1"), Cursor: history.Cursor{"": 1},
		}))
		halfway, halfwayResets := under.Announced("usr_1", "a"), under.Resets("usr_1", "a")
		require.NoError(t, sink.Write(t.Context(), "usr_1", appendLast(conv, entries("2"), history.Cursor{"": 2})))
		imported, importedResets := under.Announced("usr_1", "a"), under.Resets("usr_1", "a")
		require.NoError(t, sink.Write(t.Context(), "usr_1", appendLast(conv, nil, history.Cursor{"": 3})))
		described := under.Resets("usr_1", "a")
		require.NoError(t, sink.Write(t.Context(), "usr_1", replace(conv, nil, nil)))

		assert.Equal(t, 1, halfway, "the session created is announced at once")
		assert.Zero(t, halfwayResets, "its items are reset by the last write of the import")
		assert.Equal(t, 2, imported)
		assert.Equal(t, 1, importedResets)
		assert.Equal(t, 1, described, "nothing to reload when only the cursor moved")
		assert.Equal(t, 4, under.Announced("usr_1", "a"))
		assert.Equal(t, 2, under.Resets("usr_1", "a"), "importing again drops the entries")
		assert.Zero(t, under.Announced("usr_2", "a"))
	})

	t.Run("announces an append of one write without resetting the items", func(t *testing.T) {
		under := newSink(t)
		sink := under.Sink
		require.NoError(t, sink.Write(t.Context(), "usr_1", replace(conv, entries("1"), history.Cursor{"": 1})))
		grown := conv
		grown.Size = 20

		require.NoError(t, sink.Write(t.Context(), "usr_1", appendLast(grown, entries("2"), history.Cursor{"": 2})))

		assert.Equal(t, 2, under.Announced("usr_1", "a"))
		assert.Equal(t, 1, under.Resets("usr_1", "a"), "the clients add the items appended to those they hold")
	})

	t.Run("announces the items reset after a replacing import cut short", func(t *testing.T) {
		under := newSink(t)
		sink := under.Sink
		cut := conv
		cut.Size = 0
		require.NoError(t, sink.Write(t.Context(), "usr_1", history.Write{
			Conversation: cut, Replace: true, Entries: entries("1"), Cursor: history.Cursor{"": 1},
		}))
		require.NoError(t, sink.Write(t.Context(), "usr_1", history.Write{Conversation: cut, Entries: entries("2"), Cursor: history.Cursor{"": 2}}))

		require.NoError(t, sink.Write(t.Context(), "usr_1", appendLast(conv, entries("3"), history.Cursor{"": 3})))

		assert.Equal(t, 1, under.Resets("usr_1", "a"), "the import resuming it announces them all")
	})

	t.Run("announces an append of several writes without resetting the items", func(t *testing.T) {
		under := newSink(t)
		sink := under.Sink
		require.NoError(t, sink.Write(t.Context(), "usr_1", replace(conv, entries("1"), history.Cursor{"": 1})))
		grown := conv
		grown.Size = 20

		require.NoError(t, sink.Write(t.Context(), "usr_1", history.Write{Conversation: conv, Entries: entries("2"), Cursor: history.Cursor{"": 2}}))
		require.NoError(t, sink.Write(t.Context(), "usr_1", appendLast(grown, entries("3"), history.Cursor{"": 3})))

		assert.Equal(t, 1, under.Resets("usr_1", "a"))
	})
}
