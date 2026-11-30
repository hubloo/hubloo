package historytest

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/history"
)

// NewSink builds the Sink under test, empty.
type NewSink func(t *testing.T) history.Sink

// SinkContract is the suite every Sink passes: what it keeps lets an importer that remembers
// nothing read on from where the last import stopped.
func SinkContract(t *testing.T, newSink NewSink) {
	t.Helper()
	conv := history.Conversation{ID: "a", Cwd: "/work/a", Title: "First", Size: 10}

	t.Run("knows nothing of a conversation never imported", func(t *testing.T) {
		sink := newSink(t)

		_, found, err := sink.Imported(t.Context(), "usr_1", "a")

		require.NoError(t, err)
		assert.False(t, found)
	})

	t.Run("keeps the last cursor and description of each conversation", func(t *testing.T) {
		sink := newSink(t)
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
		assert.Equal(t, history.Imported{Cursor: history.Cursor{"": 3}, Size: 12, Title: "Renamed"}, kept)
		assert.False(t, otherUser)
	})

	t.Run("forgets the cursor of a conversation imported again", func(t *testing.T) {
		sink := newSink(t)
		require.NoError(t, sink.ImportConversation(t.Context(), "usr_1", conv))
		require.NoError(t, sink.AppendEntries(t.Context(), "usr_1", conv, entries("1"), history.Cursor{"": 1}))
		require.NoError(t, sink.ImportConversation(t.Context(), "usr_1", conv))

		kept, found, err := sink.Imported(t.Context(), "usr_1", "a")

		require.NoError(t, err)
		assert.True(t, found)
		assert.Empty(t, kept.Cursor)
	})
}
