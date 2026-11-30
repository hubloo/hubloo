// The race detector slows SQLite down tens of times, which a measure of speed cannot bear:
// scripts/coverage.sh runs this test apart, without it.

//go:build !race

package sqlite_test

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/search"
	"github.com/hubloo/hubloo/internal/search/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

const (
	largeSessions = 2_000
	largeItems    = 100_000
	// largeBudget is the longest a search of the large index may take. It answers in tens of
	// milliseconds; ranking every match, or reading every item of the user, takes seconds.
	largeBudget = 500 * time.Millisecond
)

// The search stays fast on a large index: for a word in a tenth of the items, the first keystroke
// of a word, the first two, a word of one item and a word of none.
func TestSearchStaysFastOnALargeIndex(t *testing.T) {
	if testing.Short() {
		t.Skip("fills a large index")
	}
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	filled := time.Now()
	tx, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	_, err = tx.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO sessions (id, user_id, machine_id, kind, title, state, cwd, settings, unread, archived,
			created_at, updated_at)
		SELECT 'ses_' || i, ?, '', 'claude_code', 'session ' || i || ' on w' || (i % 50), 0, '', x'', 0, i % 3 = 0,
			i * 1000000000, i * 1000000000 FROM n`, largeSessions, owner.ID)
	require.NoError(t, err)
	_, err = tx.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO items (id, session_id, user_id, position, content, text, created_at, updated_at)
		SELECT 'itm_' || i, 'ses_' || ((i % ?) + 1), ?, i, x'',
			'the agent wrote w' || (i % 5000) || ' then word' || i || ' while '
				|| CASE WHEN i % 10 = 0 THEN 'login' ELSE 'other' END || ' wx' || (i % 997) || ' works',
			i * 1000000, i * 1000000 FROM n`, largeItems, largeSessions, owner.ID)
	require.NoError(t, err)
	require.NoError(t, tx.Commit())
	t.Logf("filled in %s", time.Since(filled))
	index := sqlite.New(db)

	for _, query := range []string{"login", "w", "wo", "word123", "nowhere"} {
		start := time.Now()
		hits, err := index.Search(t.Context(), owner.ID, query, search.MaxLimit)
		took := time.Since(start)

		require.NoError(t, err, query)
		assert.Less(t, took, largeBudget, "query %q", query)
		t.Logf("%q: %d hits in %s", query, len(hits), took)
	}
}
