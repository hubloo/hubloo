package historytest

import (
	"context"
	"encoding/json"
	"errors"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/history"
)

// Message is a message a Seeder writes into a conversation.
type Message struct {
	Role history.Role
	Text string
}

// User is a message of the user.
func User(text string) Message { return Message{Role: history.RoleUser, Text: text} }

// Assistant is a message of the assistant.
func Assistant(text string) Message { return Message{Role: history.RoleAssistant, Text: text} }

// Seeder writes conversations the way the executor of the implementation under test does, as
// another process would.
type Seeder interface {
	// Create writes a new conversation started in cwd.
	Create(t *testing.T, id, cwd string, messages ...Message)
	// Append adds messages to an existing conversation.
	Append(t *testing.T, id string, messages ...Message)
	// Rewrite replaces what an existing conversation holds with fewer messages.
	Rewrite(t *testing.T, id string, messages ...Message)
	// AppendSubagent adds messages a sub-agent of an existing conversation wrote.
	AppendSubagent(t *testing.T, id, agentID string, messages ...Message)
}

// NewSource builds the Source under test over an empty history, and the Seeder that fills it.
type NewSource func(t *testing.T) (history.Source, Seeder)

func find(t *testing.T, convs []history.Conversation, id string) history.Conversation {
	t.Helper()
	for _, conv := range convs {
		if conv.ID == id {
			return conv
		}
	}
	require.FailNow(t, "conversation not listed", id)
	return history.Conversation{}
}

func roles(entries []history.Entry) []history.Role {
	out := make([]history.Role, 0, len(entries))
	for _, entry := range entries {
		out = append(out, entry.Role)
	}
	return out
}

// ReadAll gets the conversation and reads its entries after from, gathering the batches.
func ReadAll(ctx context.Context, source history.Source, id string, from history.Cursor) ([]history.Entry, history.ReadResult, error) {
	conv, err := source.Get(ctx, id)
	if err != nil {
		return nil, history.ReadResult{}, err //nolint:wrapcheck // the error of the source under test, as it is
	}
	var read []history.Entry
	result, err := source.Read(ctx, conv, from, func(batch history.Batch) error {
		read = append(read, batch.Entries...)
		return nil
	})
	return read, result, err //nolint:wrapcheck // the error of the source under test, as it is
}

// SourceContract is the suite every Source passes.
func SourceContract(t *testing.T, newSource NewSource) {
	t.Helper()

	t.Run("lists nothing in an empty history", func(t *testing.T) {
		source, _ := newSource(t)

		convs, err := source.List(t.Context())

		require.NoError(t, err)
		assert.Empty(t, convs)
	})

	t.Run("lists the conversations", func(t *testing.T) {
		source, seeder := newSource(t)
		seeder.Create(t, "6f1c0d2e-1111-4a5b-8c9d-000000000001", "/work/alpha",
			User("Rename the parser"), Assistant("Renamed."))
		seeder.Create(t, "6f1c0d2e-1111-4a5b-8c9d-000000000002", "/work/beta",
			User("Add a test"), Assistant("Added."), User("Thanks"))

		convs, err := source.List(t.Context())

		require.NoError(t, err)
		require.Len(t, convs, 2)
		alpha := find(t, convs, "6f1c0d2e-1111-4a5b-8c9d-000000000001")
		assert.Equal(t, "/work/alpha", alpha.Cwd)
		assert.Equal(t, "Rename the parser", alpha.Title)
		assert.Equal(t, 2, alpha.MessageCount)
		assert.NotEmpty(t, alpha.Path)
		assert.False(t, alpha.StartedAt.IsZero())
		assert.False(t, alpha.UpdatedAt.Before(alpha.StartedAt))
		assert.Equal(t, 3, find(t, convs, "6f1c0d2e-1111-4a5b-8c9d-000000000002").MessageCount)
	})

	t.Run("gets a conversation by its identifier", func(t *testing.T) {
		source, seeder := newSource(t)
		id := "6f1c0d2e-1111-4a5b-8c9d-000000000007"
		seeder.Create(t, id, "/work/alpha", User("One"), Assistant("Two"))

		conv, err := source.Get(t.Context(), id)
		require.NoError(t, err)
		convs, err := source.List(t.Context())
		require.NoError(t, err)

		assert.Equal(t, find(t, convs, id), conv)
	})

	t.Run("reads the entries in order, in batches", func(t *testing.T) {
		source, seeder := newSource(t)
		id := "6f1c0d2e-1111-4a5b-8c9d-000000000003"
		seeder.Create(t, id, "/work/alpha", User("One"), Assistant("Two"), User("Three"))

		read, result, err := ReadAll(t.Context(), source, id, nil)

		require.NoError(t, err)
		assert.Equal(t, []history.Role{history.RoleUser, history.RoleAssistant, history.RoleUser}, roles(read))
		for _, entry := range read {
			assert.True(t, json.Valid(entry.Raw))
			assert.NotEmpty(t, entry.UUID)
			assert.False(t, entry.Timestamp.IsZero())
			assert.False(t, entry.Subagent)
		}
		assert.NotEmpty(t, result.Cursor)
	})

	t.Run("reads only what was appended", func(t *testing.T) {
		source, seeder := newSource(t)
		id := "6f1c0d2e-1111-4a5b-8c9d-000000000004"
		seeder.Create(t, id, "/work/alpha", User("One"), Assistant("Two"))
		_, first, err := ReadAll(t.Context(), source, id, nil)
		require.NoError(t, err)

		seeder.Append(t, id, User("Three"))
		appended, next, err := ReadAll(t.Context(), source, id, first.Cursor)
		require.NoError(t, err)
		again, _, err := ReadAll(t.Context(), source, id, next.Cursor)
		require.NoError(t, err)
		conv, err := source.Get(t.Context(), id)
		require.NoError(t, err)

		assert.Equal(t, []history.Role{history.RoleUser}, roles(appended))
		assert.NotEqual(t, first.Cursor, next.Cursor)
		assert.Empty(t, again)
		assert.Equal(t, 3, conv.MessageCount)
	})

	t.Run("reads the entries of the sub-agents after the conversation", func(t *testing.T) {
		source, seeder := newSource(t)
		id := "6f1c0d2e-1111-4a5b-8c9d-00000000000a"
		seeder.Create(t, id, "/work/alpha", User("Look around"), Assistant("Asking a helper."))
		before, err := source.Get(t.Context(), id)
		require.NoError(t, err)
		seeder.AppendSubagent(t, id, "helper", User("Find the parser"))

		read, first, err := ReadAll(t.Context(), source, id, nil)
		require.NoError(t, err)
		seeder.AppendSubagent(t, id, "helper", Assistant("Found it"))
		appended, _, err := ReadAll(t.Context(), source, id, first.Cursor)
		require.NoError(t, err)
		after, err := source.Get(t.Context(), id)
		require.NoError(t, err)

		require.Len(t, read, 3)
		assert.False(t, read[1].Subagent)
		assert.True(t, read[2].Subagent)
		assert.Equal(t, "helper", read[2].AgentID)
		require.Len(t, appended, 1)
		assert.Equal(t, history.RoleAssistant, appended[0].Role)
		assert.Equal(t, "helper", appended[0].AgentID)
		assert.Greater(t, after.Size, before.Size)
	})

	t.Run("refuses to read on from a conversation rewritten shorter", func(t *testing.T) {
		source, seeder := newSource(t)
		id := "6f1c0d2e-1111-4a5b-8c9d-000000000009"
		seeder.Create(t, id, "/work/alpha", User("One"), Assistant("Two"), User("Three"))
		_, first, err := ReadAll(t.Context(), source, id, nil)
		require.NoError(t, err)

		seeder.Rewrite(t, id, User("Again"))
		_, _, err = ReadAll(t.Context(), source, id, first.Cursor)
		require.ErrorIs(t, err, history.ErrConversationRewritten)
		read, _, err := ReadAll(t.Context(), source, id, nil)
		require.NoError(t, err)

		assert.Len(t, read, 1)
	})

	t.Run("stops reading at the first error of the handler", func(t *testing.T) {
		source, seeder := newSource(t)
		id := "6f1c0d2e-1111-4a5b-8c9d-000000000008"
		seeder.Create(t, id, "/work/alpha", User("One"))
		refused := errors.New("refused")

		conv, err := source.Get(t.Context(), id)
		require.NoError(t, err)
		_, err = source.Read(t.Context(), conv, nil, func(history.Batch) error { return refused })

		require.ErrorIs(t, err, refused)
	})

	t.Run("finds no unknown conversation", func(t *testing.T) {
		source, seeder := newSource(t)
		seeder.Create(t, "6f1c0d2e-1111-4a5b-8c9d-000000000005", "/work/alpha", User("One"))

		for _, id := range []string{"6f1c0d2e-1111-4a5b-8c9d-00000000000f", "", "../6f1c0d2e-1111-4a5b-8c9d-000000000005"} {
			_, _, err := ReadAll(t.Context(), source, id, nil)
			require.ErrorIs(t, err, history.ErrConversationNotFound, id)
			_, err = source.Get(t.Context(), id)
			require.ErrorIs(t, err, history.ErrConversationNotFound, id)
		}
	})

	t.Run("stops listing when cancelled", func(t *testing.T) {
		source, seeder := newSource(t)
		seeder.Create(t, "6f1c0d2e-1111-4a5b-8c9d-000000000006", "/work/alpha", User("One"))
		ctx, cancel := context.WithCancel(t.Context())
		cancel()

		_, err := source.List(ctx)

		require.ErrorIs(t, err, context.Canceled)
	})
}

// NewWatcher builds the Watcher under test over an empty history, looking at it at least every
// Interval, and the Seeder that fills it.
type NewWatcher func(t *testing.T) (history.Watcher, Seeder)

// Interval is the longest a Watcher under the contract may take to notice a change.
const Interval = 50 * time.Millisecond

func next(t *testing.T, changes <-chan history.Change) history.Change {
	t.Helper()
	select {
	case change, ok := <-changes:
		require.True(t, ok, "the watch ended")
		return change
	case <-time.After(wait):
		require.FailNow(t, "no change reported")
		return history.Change{}
	}
}

// settle returns the changes reported until the watcher stays quiet for a few intervals.
func settle(changes <-chan history.Change) []history.Change {
	var reported []history.Change
	for {
		select {
		case change := <-changes:
			reported = append(reported, change)
		case <-time.After(6 * Interval):
			return reported
		}
	}
}

// WatcherContract is the suite every Watcher passes.
func WatcherContract(t *testing.T, newWatcher NewWatcher) {
	t.Helper()

	t.Run("reports a new conversation, then its growth", func(t *testing.T) {
		watcher, seeder := newWatcher(t)
		changes, err := watcher.Watch(t.Context())
		require.NoError(t, err)
		id := "6f1c0d2e-2222-4a5b-8c9d-000000000001"

		seeder.Create(t, id, "/work/alpha", User("One"))
		created := next(t, changes)
		settle(changes)
		for _, text := range []string{"Two", "Three", "Four"} {
			seeder.Append(t, id, Assistant(text))
		}
		appended := next(t, changes)
		rest := settle(changes)

		assert.Equal(t, history.ChangeCreated, created.Kind)
		assert.Equal(t, id, created.ConversationID)
		assert.NotEmpty(t, created.Path)
		want := history.Change{Kind: history.ChangeAppended, ConversationID: id, Path: created.Path}
		assert.Equal(t, want, appended)
		assert.LessOrEqual(t, len(rest), 2, "a burst of writes is reported in a few changes at most")
		for _, change := range rest {
			assert.Equal(t, want, change)
		}
	})

	t.Run("tells a conversation being written is live", func(t *testing.T) {
		watcher, seeder := newWatcher(t)
		id := "6f1c0d2e-2222-4a5b-8c9d-000000000002"
		seeder.Create(t, id, "/work/alpha", User("One"))

		live, err := watcher.IsLive(t.Context(), history.Conversation{ID: id})
		require.NoError(t, err)
		_, err = watcher.IsLive(t.Context(), history.Conversation{ID: "6f1c0d2e-2222-4a5b-8c9d-00000000000f"})

		assert.True(t, live)
		require.ErrorIs(t, err, history.ErrConversationNotFound)
	})

	t.Run("ends the watch with its context", func(t *testing.T) {
		watcher, _ := newWatcher(t)
		ctx, cancel := context.WithCancel(t.Context())
		changes, err := watcher.Watch(ctx)
		require.NoError(t, err)

		cancel()

		select {
		case _, ok := <-changes:
			assert.False(t, ok)
		case <-time.After(wait):
			require.FailNow(t, "the watch did not end")
		}
	})
}
