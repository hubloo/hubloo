// The race detector slows SQLite down tens of times, which a measure of speed cannot bear:
// scripts/coverage.sh runs this test apart, without it.

//go:build !race

package sqlite_test

import (
	"context"
	"strconv"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/item/itemtest"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	"github.com/hubloo/hubloo/internal/session/sqlite"
)

const (
	largeItems = 3_000
	largePaths = 1_000
	// largeDeleteBudget is the longest the deletion of the large session may take: it only marks
	// the session. Removing its rows from the search indexes in one transaction takes seconds.
	largeDeleteBudget = 500 * time.Millisecond
	// largeWaitBudget is the longest a write may wait while the purge runs: a batch holds the
	// write lock about 200 ms, longer on a busy machine, and a write that waits past the busy
	// timeout of the database, 5 s, fails.
	largeWaitBudget = 2 * time.Second
	// largeHeapLimit bounds the memory SQLite may take while the purge runs; a deletion in one
	// transaction runs out of memory on a session of the size of a user of years.
	largeHeapLimit = 64 << 20
)

// Deleting a large session returns at once, and the writes of the other sessions go on while the
// purge removes its rows, within a bounded memory.
func TestDeletingKeepsTheWritesFlowingOnALargeSession(t *testing.T) {
	if testing.Short() {
		t.Skip("fills a large session")
	}
	db, repo, owner := setUp(t)
	// One connection, whose memory SQLite bounds: the writes wait for it as they would for the lock.
	db.SetMaxOpenConns(1)
	_, err := db.ExecContext(t.Context(), "PRAGMA hard_heap_limit = "+strconv.Itoa(largeHeapLimit))
	require.NoError(t, err)
	large, other := sessiontest.Full(), sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, large))
	require.NoError(t, repo.Create(t.Context(), owner, other))
	filled := time.Now()
	_, err = db.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO items (id, session_id, user_id, position, content, text, created_at, updated_at)
		SELECT 'itm_' || i, ?, ?, i, x'',
			'the agent wrote w' || (i % 5000) || ' then word' || i || ' while wx' || (i % 997)
				|| ' works on the file' || (i % 300) || '.go of the module m' || (i % 41)
				|| ' and runs the tests t' || (i % 1999) || ' again with the flag f' || (i % 13),
			i, i FROM n`, largeItems, large.GetId(), owner)
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO session_paths (session_id, user_id, path)
		SELECT ?, ?, 'internal/pkg' || (i % 300) || '/file' || i || '.go' FROM n`, largePaths, large.GetId(), owner)
	require.NoError(t, err)
	t.Logf("filled in %s", time.Since(filled))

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
		_, err := sqlite.Purge(ctx, db)
		purged <- err
	}()
	items := itemsqlite.New(db)
	var longest time.Duration
	for done := false; !done; {
		select {
		case err := <-purged:
			require.NoError(t, err)
			done = true
		case <-time.After(20 * time.Millisecond):
			write := time.Now()
			require.NoError(t, items.Upsert(t.Context(), owner, itemtest.Text(other.GetId(), "still written")))
			longest = max(longest, time.Since(write))
		}
	}
	t.Logf("purged in %s, the longest write waited %s", time.Since(start), longest)
	assert.Less(t, longest, largeWaitBudget)
	assert.Zero(t, count(t, db, "SELECT count(*) FROM items WHERE session_id = ?", large.GetId()))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM sessions WHERE id = ?", large.GetId()))
}
