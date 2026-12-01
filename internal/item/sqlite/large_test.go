// The race detector slows SQLite down tens of times, which a measure of speed cannot bear:
// scripts/coverage.sh runs this test apart, without it.

//go:build !race

package sqlite_test

import (
	"context"
	"database/sql"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/item/itemtest"
	"github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
)

const (
	largeAgentItems = 1_000
	// largeAgentItemSize is the size of the content of each, that of a long tool output: the
	// session holds about 32 MB, more than SQLite may take.
	largeAgentItemSize = 32 << 10
	// largeAgentHeapLimit bounds the memory SQLite may take while the backfill runs; keeping the
	// agents of the session in one transaction runs out of it.
	largeAgentHeapLimit = 16 << 20
	// largeAgentWaitShare is the largest part of the time keeping the agents of the session in one
	// transaction takes, measured in the same run, that a write may wait while the backfill runs.
	largeAgentWaitShare = 2
)

// fillLargeImport stores a large imported session whose agents are not kept yet: the items of one
// sub-agent, each with a large content.
func fillLargeImport(t *testing.T, db *sql.DB, owner, sessionID string) {
	t.Helper()
	it := itemtest.Agent(sessionID, "toolu_1", "")
	it.Content = &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
		Name: "Bash", Output: strings.Repeat("o", largeAgentItemSize),
	}}
	it.SessionId = ""
	content, err := proto.Marshal(it)
	require.NoError(t, err)
	tx, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	for i := 1; i <= largeAgentItems; i++ {
		_, err := tx.ExecContext(t.Context(), `INSERT INTO items
			(id, session_id, user_id, position, content, text, created_at, updated_at)
			VALUES (?, ?, ?, ?, ?, '', 0, 0)`, sessionID+"_"+strconv.Itoa(i), sessionID, owner, i, content)
		require.NoError(t, err)
	}
	require.NoError(t, tx.Commit())
	_, err = db.ExecContext(t.Context(), "INSERT INTO items_agent_pending (session_id, user_id) VALUES (?, ?)",
		sessionID, owner)
	require.NoError(t, err)
}

// newLargeImport returns a database holding a large imported session and another session of the
// same user.
func newLargeImport(t *testing.T) (db *sql.DB, items item.ItemRepository, owner, large, other string) {
	t.Helper()
	db, items, owner, large = setUp(t)
	s := sessiontest.Full()
	require.NoError(t, sessionsqlite.New(db).Create(t.Context(), owner, s))
	fillLargeImport(t, db, owner, large)
	return db, items, owner, large, s.GetId()
}

// agentsInOneTransaction returns how long keeping the agents of the large session takes in one
// transaction, the time a write would wait without the batches.
func agentsInOneTransaction(t *testing.T) time.Duration {
	t.Helper()
	db, _, _, large, _ := newLargeImport(t)
	start := time.Now()
	_, err := db.ExecContext(t.Context(), "UPDATE items SET agent_id = 'toolu_1' WHERE session_id = ?", large)
	require.NoError(t, err)
	return time.Since(start)
}

// The backfill of the agents of a large session runs within a bounded memory while the writes of
// the other sessions go on, each waiting far less than it would for the session in one
// transaction, and its pages of one agent are right all along.
func TestBackfillingTheAgentsKeepsTheWritesFlowingOnALargeSession(t *testing.T) {
	if testing.Short() {
		t.Skip("fills a large session")
	}
	before := agentsInOneTransaction(t)
	sqlitetest.AssertWritesFlowed(t, func(t *testing.T) ([]time.Duration, time.Duration) {
		t.Helper()
		waits := backfillLarge(t)
		return waits, max(before, agentsInOneTransaction(t)) / largeAgentWaitShare
	})
}

// backfillLarge backfills the agents of a large session and returns how long each write of another
// session waited meanwhile.
func backfillLarge(t *testing.T) []time.Duration {
	t.Helper()
	db, items, owner, large, other := newLargeImport(t)
	// One connection, whose memory SQLite bounds: the writes wait for it as they would for the lock.
	db.SetMaxOpenConns(1)
	_, err := db.ExecContext(t.Context(), "PRAGMA hard_heap_limit = "+strconv.Itoa(largeAgentHeapLimit))
	require.NoError(t, err)
	page, more, err := items.ListAgentPage(t.Context(), owner, large, "toolu_1", 0, 10)
	require.NoError(t, err)
	require.Len(t, page, 10)
	require.True(t, more)

	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	backfilled := make(chan error, 1)
	start := time.Now()
	go func() {
		_, err := sqlite.BackfillAgents(ctx, db)
		backfilled <- err
	}()
	var waits []time.Duration
	for done := false; !done; {
		select {
		case err := <-backfilled:
			require.NoError(t, err)
			done = true
		case <-time.After(20 * time.Millisecond):
			write := time.Now()
			require.NoError(t, items.Upsert(t.Context(), owner, itemtest.Text(other, "still written")))
			waits = append(waits, time.Since(write))
		}
	}
	t.Logf("backfilled in %s", time.Since(start))
	var kept int
	require.NoError(t, db.QueryRowContext(t.Context(),
		"SELECT count(*) FROM items WHERE session_id = ? AND agent_id = 'toolu_1'", large).Scan(&kept))
	assert.Equal(t, largeAgentItems, kept)
	main, more, err := items.ListAgentPage(t.Context(), owner, large, "", 0, 10)
	require.NoError(t, err)
	assert.Empty(t, main)
	assert.False(t, more)
	return waits
}
