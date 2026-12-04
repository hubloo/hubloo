// The race detector slows SQLite down tens of times, which a measure of speed cannot bear:
// scripts/coverage.sh runs this test apart, without it.

//go:build !race

package sqlite_test

import (
	"context"
	"database/sql"
	"strconv"
	"testing"
	"time"

	"github.com/rs/zerolog"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/item/itemtest"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	"github.com/hubloo/hubloo/internal/session/sqlite"
)

const (
	largeItems  = 3_000
	largePaths  = 1_000
	largeEvents = 3_000
	// largeDeleteBudget is the longest the deletion of the large session may take: it only marks
	// the session. Removing its rows from the search indexes in one transaction takes seconds.
	largeDeleteBudget = 500 * time.Millisecond
	// largeWaitShare is the largest part of the time a one-transaction purge of the same session
	// takes, measured before and after in the same run, that a write may wait while the batched
	// purge runs: a batch holds the write lock about 200 ms, a one-transaction purge for all of it,
	// which a write started with it waits for. Both slow down alike on a busy machine, which a
	// fixed bound would not follow; the slower of the two measures follows a load that changes
	// during the test.
	largeWaitShare = 2
	// largeHeapLimit bounds the memory SQLite may take while the purge runs; a deletion in one
	// transaction runs out of memory on a session of the size of a user of years.
	largeHeapLimit = 64 << 20
)

// fillLarge adds to a session the items, the touched paths and the events of a large one.
func fillLarge(t *testing.T, db *sql.DB, owner, sessionID string) {
	t.Helper()
	_, err := db.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO items (id, session_id, user_id, position, content, text, created_at, updated_at)
		SELECT ? || '_' || i, ?, ?, i, x'',
			'the agent wrote w' || (i % 5000) || ' then word' || i || ' while wx' || (i % 997)
				|| ' works on the file' || (i % 300) || '.go of the module m' || (i % 41)
				|| ' and runs the tests t' || (i % 1999) || ' again with the flag f' || (i % 13),
			i, i FROM n`, largeItems, sessionID, sessionID, owner)
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO session_paths (session_id, user_id, path)
		SELECT ?, ?, 'internal/pkg' || (i % 300) || '/file' || i || '.go' FROM n`, largePaths, sessionID, owner)
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO events (user_id, seq, session_id, time, payload)
		SELECT ?, (SELECT COALESCE(MAX(seq), 0) FROM events WHERE user_id = ?) + i, ?, i, randomblob(2000) FROM n`,
		largeEvents, owner, owner, sessionID)
	require.NoError(t, err)
}

// oneTransaction returns how long removing the rows of a large session deleted takes in one
// transaction, the time a write would wait without the batches.
func oneTransaction(t *testing.T) time.Duration {
	t.Helper()
	db, repo, owner := setUp(t)
	large := sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, large))
	fillLarge(t, db, owner, large.GetId())
	_, err := repo.Delete(t.Context(), owner, large.GetId())
	require.NoError(t, err)
	start := time.Now()
	removed, err := sqlite.PurgeBatch(t.Context(), db, time.Hour)
	took := time.Since(start)
	require.NoError(t, err)
	require.Equal(t, int64(largeItems+largePaths+largeEvents+1), removed)
	return took
}

// Deleting a large session returns at once, and the writes of the other sessions go on while the
// purge removes its rows, within a bounded memory, each waiting far less than it would for the
// rows removed in one transaction.
func TestDeletingKeepsTheWritesFlowingOnALargeSession(t *testing.T) {
	if testing.Short() {
		t.Skip("fills a large session")
	}
	before := oneTransaction(t)
	sqlitetest.AssertWritesFlowed(t, func(t *testing.T) ([]time.Duration, time.Duration) {
		t.Helper()
		waits := deleteLarge(t)
		return waits, max(before, oneTransaction(t)) / largeWaitShare
	})
}

// deleteLarge deletes a large session and returns how long each write of another session waited
// while the purge removed its rows.
func deleteLarge(t *testing.T) []time.Duration {
	t.Helper()
	db, repo, owner := setUp(t)
	// One connection, whose memory SQLite bounds: the writes wait for it as they would for the lock.
	db.SetMaxOpenConns(1)
	_, err := db.ExecContext(t.Context(), "PRAGMA hard_heap_limit = "+strconv.Itoa(largeHeapLimit))
	require.NoError(t, err)
	large, other := sessiontest.Full(), sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, large))
	require.NoError(t, repo.Create(t.Context(), owner, other))
	fillLarge(t, db, owner, large.GetId())

	start := time.Now()
	_, err = repo.Delete(t.Context(), owner, large.GetId())
	took := time.Since(start)
	require.NoError(t, err)
	assert.Less(t, took, largeDeleteBudget)
	t.Logf("deleted in %s", took)

	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	purged := make(chan error, 1)
	start = time.Now()
	go func() {
		_, err := sqlite.Purge(ctx, db, zerolog.Nop())
		purged <- err
	}()
	items := itemsqlite.New(db, zerolog.Nop())
	var waits []time.Duration
	for done := false; !done; {
		select {
		case err := <-purged:
			require.NoError(t, err)
			done = true
		case <-time.After(20 * time.Millisecond):
			write := time.Now()
			require.NoError(t, items.Upsert(t.Context(), owner, itemtest.Text(other.GetId(), "still written")))
			waits = append(waits, time.Since(write))
		}
	}
	t.Logf("purged in %s", time.Since(start))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM items WHERE session_id = ?", large.GetId()))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM events WHERE session_id = ?", large.GetId()))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM sessions WHERE id = ?", large.GetId()))
	return waits
}
