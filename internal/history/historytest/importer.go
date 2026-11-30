package historytest

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/history"
)

// NewImporter builds the Importer under test over a source and a sink.
type NewImporter func(t *testing.T, source history.Source, sink history.Sink) history.Importer

const wait = 5 * time.Second

func conversation(id string, updated time.Time) history.Conversation {
	return history.Conversation{ID: id, Cwd: "/work/" + id, UpdatedAt: updated}
}

func entries(uuids ...string) []history.Entry {
	out := make([]history.Entry, 0, len(uuids))
	for _, uuid := range uuids {
		out = append(out, history.Entry{UUID: uuid, Role: history.RoleUser, Raw: []byte(`{}`)})
	}
	return out
}

func finish(t *testing.T, job history.Job) {
	t.Helper()
	select {
	case <-job.Done():
	case <-time.After(wait):
		require.FailNow(t, "the import did not finish")
	}
}

// pathless is a sink that keeps no path.
type pathless struct{ *RecordingSink }

func (p pathless) Imported(ctx context.Context, userID, id string) (history.Imported, bool, error) {
	kept, found, err := p.RecordingSink.Imported(ctx, userID, id)
	kept.Path = ""
	return kept, found, err
}

// ImporterContract is the suite every Importer passes.
func ImporterContract(t *testing.T, newImporter NewImporter) {
	t.Helper()
	at := time.Date(2026, 11, 30, 9, 0, 0, 0, time.UTC)

	t.Run("imports every conversation in batches and reports its progress", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1", "2", "3")...)
		source.Put(conversation("b", at), entries("4")...)

		job := newImporter(t, source, sink).Start(t.Context(), "usr_1")
		finish(t, job)

		require.NoError(t, job.Err())
		assert.Equal(t, history.Progress{Total: 2, Done: 2, Imported: 2}, job.Progress())
		assert.Equal(t, []string{"a", "b"}, sink.Imports())
		assert.Equal(t, []string{"1", "2", "3"}, sink.Stored("usr_1", "a"))
		assert.Equal(t, []string{"4"}, sink.Stored("usr_1", "b"))
		assert.Equal(t, history.Cursor{"": 3}, sink.LastCursor("usr_1", "a"))
		for _, call := range sink.Calls() {
			assert.Equal(t, "usr_1", call.UserID)
		}
	})

	t.Run("appends only what was written since the last import", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1")...)
		source.Put(conversation("b", at), entries("2")...)
		importer := newImporter(t, source, sink)
		finish(t, importer.Start(t.Context(), "usr_1"))
		calls := len(sink.Calls())

		source.Put(conversation("b", at.Add(time.Minute)), entries("2", "3")...)
		job := importer.Start(t.Context(), "usr_1")
		finish(t, job)

		assert.Equal(t, []string{"a", "b"}, sink.Imports(), "nothing is imported twice")
		assert.Equal(t, []string{"2", "3"}, sink.Stored("usr_1", "b"))
		assert.Equal(t, history.Cursor{"": 1}, source.LastRead("b"))
		assert.Len(t, sink.Calls(), calls+2, "the new entries, then the new description")
		assert.Equal(t, history.Progress{Total: 2, Done: 2, Imported: 1}, job.Progress())
	})

	t.Run("imports again from the start a conversation now kept in another file", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		first := conversation("a", at)
		first.Path = "/history/-work-old/a.jsonl"
		source.Put(first, entries("1", "2")...)
		importer := newImporter(t, source, sink)
		require.NoError(t, importer.Import(t.Context(), "usr_1", "a"))

		twin := first
		twin.Path = "/history/-work-new/a.jsonl"
		source.Put(twin, entries("7", "8")...)
		require.NoError(t, importer.Import(t.Context(), "usr_1", "a"))
		require.NoError(t, newImporter(t, source, sink).Import(t.Context(), "usr_1", "a"))

		assert.Equal(t, []string{"a", "a"}, sink.Imports(), "the move is imported once, and kept by the sink")
		assert.Equal(t, []string{"7", "8"}, sink.Stored("usr_1", "a"))
		assert.Nil(t, source.LastRead("a"), "the new file is read from the start")
	})

	t.Run("trusts a state the sink kept without a path", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		conv := conversation("a", at)
		conv.Path = "/history/-work-old/a.jsonl"
		source.Put(conv, entries("1")...)
		require.NoError(t, newImporter(t, source, sink).Import(t.Context(), "usr_1", "a"))
		calls := len(sink.Calls())

		require.NoError(t, newImporter(t, source, pathless{sink}).Import(t.Context(), "usr_1", "a"))

		assert.Len(t, sink.Calls(), calls, "an unchanged conversation is left alone")
	})

	t.Run("keeps the title of a conversation while importing it", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		named := conversation("a", at)
		named.Title = "Named"
		source.Put(named, entries("1", "2", "3")...)

		require.NoError(t, newImporter(t, source, sink).Import(t.Context(), "usr_1", "a"))

		for _, call := range sink.Calls() {
			assert.Equal(t, "Named", call.Conversation.Title)
		}
	})

	t.Run("updates a conversation whose description alone changed", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1")...)
		importer := newImporter(t, source, sink)
		require.NoError(t, importer.Import(t.Context(), "usr_1", "a"))

		renamed := conversation("a", at.Add(time.Second))
		renamed.Title = "Renamed"
		source.Put(renamed, entries("1")...)
		require.NoError(t, importer.Import(t.Context(), "usr_1", "a"))

		calls := sink.Calls()
		last := calls[len(calls)-1]
		assert.Empty(t, last.Entries)
		assert.Equal(t, "Renamed", last.Conversation.Title)
		assert.Equal(t, []string{"1"}, sink.Stored("usr_1", "a"))
	})

	t.Run("imports again a conversation rewritten shorter", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1", "2", "3")...)
		importer := newImporter(t, source, sink)
		require.NoError(t, importer.Import(t.Context(), "usr_1", "a"))

		source.Put(conversation("a", at.Add(time.Second)), entries("9")...)
		require.NoError(t, importer.Import(t.Context(), "usr_1", "a"))

		assert.Equal(t, []string{"a", "a"}, sink.Imports())
		assert.Equal(t, []string{"9"}, sink.Stored("usr_1", "a"))
	})

	t.Run("keeps the imports of each user apart", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1")...)
		importer := newImporter(t, source, sink)

		finish(t, importer.Start(t.Context(), "usr_1"))
		finish(t, importer.Start(t.Context(), "usr_2"))

		assert.Equal(t, []string{"a", "a"}, sink.Imports())
		assert.Equal(t, []string{"1"}, sink.Stored("usr_2", "a"))
	})

	t.Run("counts the conversations that fail and goes on", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1")...)
		source.Put(conversation("b", at), entries("2")...)
		source.Put(conversation("c", at), entries("3")...)
		source.FailRead("a", errors.New("unreadable"))
		sink.Fail("b", errors.New("full"))

		job := newImporter(t, source, sink).Start(t.Context(), "usr_1")
		finish(t, job)

		require.NoError(t, job.Err())
		assert.Equal(t, history.Progress{Total: 3, Done: 3, Imported: 1, Failed: 2}, job.Progress())
		assert.Equal(t, []string{"3"}, sink.Stored("usr_1", "c"))
	})

	t.Run("skips the conversations a session of the service holds", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1")...)
		source.Put(conversation("b", at), entries("2")...)
		sink.Fail("a", fmt.Errorf("session ses_1: %w", history.ErrNotImported))

		job := newImporter(t, source, sink).Start(t.Context(), "usr_1")
		finish(t, job)

		require.NoError(t, job.Err())
		assert.Equal(t, history.Progress{Total: 2, Done: 2, Imported: 1, Skipped: 1}, job.Progress())
		assert.Empty(t, sink.Stored("usr_1", "a"))
	})

	t.Run("resumes after the last batch stored when an import fails halfway", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1", "2", "3", "4")...)
		sink.FailAppend("a", 2)
		importer := newImporter(t, source, sink)

		require.Error(t, importer.Import(t.Context(), "usr_1", "a"))
		require.NoError(t, importer.Import(t.Context(), "usr_1", "a"))

		assert.Equal(t, []string{"1", "2", "3", "4"}, sink.Stored("usr_1", "a"))
		assert.Equal(t, []string{"a"}, sink.Imports())
	})

	t.Run("ends with the error of the listing", func(t *testing.T) {
		source := NewMemorySource()
		source.FailList(errors.New("no folder"))

		job := newImporter(t, source, NewRecordingSink()).Start(t.Context(), "usr_1")
		finish(t, job)

		require.ErrorContains(t, job.Err(), "no folder")
	})

	t.Run("returns at once and stops when cancelled", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		gate := source.Hold()
		source.Put(conversation("a", at), entries("1")...)
		source.Put(conversation("b", at), entries("2")...)
		importer := newImporter(t, source, sink)

		job := importer.Start(t.Context(), "usr_1")
		assert.Same(t, job, importer.Start(t.Context(), "usr_1"), "a running job is shared")
		gate <- struct{}{}
		require.Eventually(t, func() bool { return job.Progress().Done == 1 }, wait, time.Millisecond)
		job.Cancel()
		finish(t, job)

		require.ErrorIs(t, job.Err(), context.Canceled)
		assert.Equal(t, []string{"1"}, sink.Stored("usr_1", "a"))
		assert.Empty(t, sink.Stored("usr_1", "b"))
	})

	t.Run("stops its jobs when closed and starts nothing afterwards", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Hold()
		source.Put(conversation("a", at), entries("1")...)
		importer := newImporter(t, source, sink)
		running := importer.Start(t.Context(), "usr_1")

		require.NoError(t, importer.Close(t.Context()))
		select {
		case <-running.Done():
		default:
			require.FailNow(t, "Close returned before the job ended")
		}
		late := importer.Start(t.Context(), "usr_1")
		finish(t, late)

		require.ErrorIs(t, running.Err(), context.Canceled)
		require.ErrorIs(t, late.Err(), history.ErrImporterClosed)
		require.ErrorIs(t, importer.Import(t.Context(), "usr_1", "a"), history.ErrImporterClosed)
		assert.Empty(t, sink.Calls())
	})

	t.Run("stores each entry once when imports of a conversation overlap", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1", "2", "3", "4")...)
		importer := newImporter(t, source, sink)

		var wg sync.WaitGroup
		for range 4 {
			wg.Go(func() { assert.NoError(t, importer.Import(t.Context(), "usr_1", "a")) })
		}
		job := importer.Start(t.Context(), "usr_1")
		wg.Wait()
		finish(t, job)

		assert.Equal(t, []string{"1", "2", "3", "4"}, sink.Stored("usr_1", "a"))
		assert.Equal(t, []string{"a"}, sink.Imports())
	})

	t.Run("reads on from what the sink kept after a restart", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1", "2")...)
		require.NoError(t, newImporter(t, source, sink).Import(t.Context(), "usr_1", "a"))
		calls := len(sink.Calls())

		restarted := newImporter(t, source, sink)
		require.NoError(t, restarted.Import(t.Context(), "usr_1", "a"))
		assert.Len(t, sink.Calls(), calls, "an unchanged conversation is left alone")
		assert.Nil(t, source.LastRead("a"), "nor read again: the last read is still the first, from the start")
		source.Put(conversation("a", at.Add(time.Second)), entries("1", "2", "3")...)
		job := restarted.Start(t.Context(), "usr_1")
		finish(t, job)

		assert.Equal(t, []string{"a"}, sink.Imports())
		assert.Equal(t, []string{"1", "2", "3"}, sink.Stored("usr_1", "a"))
		assert.Equal(t, history.Cursor{"": 2}, source.LastRead("a"))
		assert.Equal(t, history.Progress{Total: 1, Done: 1, Imported: 1}, job.Progress())
	})

	t.Run("does not take an import cut short for a complete one after a restart", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1", "2", "3", "4")...)
		sink.FailAppend("a", 2)
		require.Error(t, newImporter(t, source, sink).Import(t.Context(), "usr_1", "a"))

		require.NoError(t, newImporter(t, source, sink).Import(t.Context(), "usr_1", "a"))

		assert.Equal(t, []string{"1", "2", "3", "4"}, sink.Stored("usr_1", "a"))
		assert.Equal(t, []string{"a"}, sink.Imports())
	})

	t.Run("lets an import waiting for another give up with its context", func(t *testing.T) {
		source := NewMemorySource()
		gate := source.Hold()
		source.Put(conversation("a", at), entries("1")...)
		importer := newImporter(t, source, NewRecordingSink())
		first := make(chan error, 1)
		go func() { first <- importer.Import(t.Context(), "usr_1", "a") }()
		require.Eventually(t, source.Waiting, wait, time.Millisecond)
		ctx, cancel := context.WithTimeout(t.Context(), 20*time.Millisecond)
		defer cancel()

		err := importer.Import(ctx, "usr_1", "a")

		require.ErrorIs(t, err, context.DeadlineExceeded)
		gate <- struct{}{}
		require.NoError(t, <-first)
	})

	t.Run("waits for the imports under way when closed", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		gate := source.Hold()
		source.Put(conversation("a", at), entries("1")...)
		importer := newImporter(t, source, sink)
		imported := make(chan error, 1)
		go func() { imported <- importer.Import(t.Context(), "usr_1", "a") }()
		require.Eventually(t, func() bool { return len(sink.Calls()) == 1 }, wait, time.Millisecond)

		closed := make(chan error, 1)
		go func() { closed <- importer.Close(t.Context()) }()
		select {
		case err := <-closed:
			require.FailNow(t, "Close returned while an import was under way", "%v", err)
		case <-time.After(20 * time.Millisecond):
		}
		gate <- struct{}{}

		require.NoError(t, <-imported)
		require.NoError(t, <-closed)
		assert.Equal(t, []string{"1"}, sink.Stored("usr_1", "a"))
	})

	t.Run("gives up waiting at the deadline of Close", func(t *testing.T) {
		source := NewMemorySource()
		gate := source.Hold()
		source.Put(conversation("a", at), entries("1")...)
		importer := newImporter(t, source, NewRecordingSink())
		go func() { _ = importer.Import(t.Context(), "usr_1", "a") }()
		require.Eventually(t, func() bool { return source.Waiting() }, wait, time.Millisecond)
		ctx, cancel := context.WithCancel(t.Context())
		cancel()

		require.ErrorIs(t, importer.Close(ctx), context.Canceled)
		gate <- struct{}{}
	})

	t.Run("outlives the context it started from", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1")...)
		ctx, cancel := context.WithCancel(t.Context())
		cancel()

		job := newImporter(t, source, sink).Start(ctx, "usr_1")
		finish(t, job)

		require.NoError(t, job.Err())
		assert.Equal(t, []string{"a"}, sink.Imports())
	})

	t.Run("imports one conversation when it changed", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1")...)
		importer := newImporter(t, source, sink)

		require.NoError(t, importer.Import(t.Context(), "usr_1", "a"))
		calls := len(sink.Calls())
		require.NoError(t, importer.Import(t.Context(), "usr_1", "a"))
		assert.Len(t, sink.Calls(), calls, "an unchanged conversation is left alone")
		source.Put(conversation("a", at.Add(time.Second)), entries("1", "2")...)
		require.NoError(t, importer.Import(t.Context(), "usr_1", "a"))

		assert.Equal(t, []string{"1", "2"}, sink.Stored("usr_1", "a"))
		require.ErrorIs(t, importer.Import(t.Context(), "usr_1", "nope"), history.ErrConversationNotFound)
	})

	t.Run("fails to import one conversation that cannot be read or stored", func(t *testing.T) {
		source, sink := NewMemorySource(), NewRecordingSink()
		source.Put(conversation("a", at), entries("1")...)
		source.Put(conversation("b", at), entries("2")...)
		source.FailRead("a", errors.New("unreadable"))
		sink.Fail("b", errors.New("full"))
		importer := newImporter(t, source, sink)

		require.ErrorContains(t, importer.Import(t.Context(), "usr_1", "a"), "unreadable")
		require.ErrorContains(t, importer.Import(t.Context(), "usr_1", "b"), "full")
	})
}
