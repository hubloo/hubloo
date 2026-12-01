// The race detector slows SQLite down tens of times, which a measure of speed cannot bear:
// scripts/coverage.sh runs this test apart, without it.

//go:build !race

package sqlite_test

import (
	"strconv"
	"strings"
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

// The search stays fast on a large index, half of whose items are those of sub-agents, before and
// after the backfill of their agents: for a word in a tenth of the items, a word in all of them,
// the first keystroke of a word, the first two, a word of one item and a word of none.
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
		INSERT INTO sessions (id, user_id, machine_id, kind, title, state, cwd, settings, archived,
			created_at, updated_at)
		SELECT 'ses_' || i, ?, '', 'claude_code', 'session ' || i || ' on w' || (i % 50), 0, '', x'', i % 3 = 0,
			i * 1000000000, i * 1000000000 FROM n`, largeSessions, owner.ID)
	require.NoError(t, err)
	_, err = tx.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO items (id, session_id, user_id, position, content, text, agent_id, created_at, updated_at)
		SELECT 'itm_' || i, 'ses_' || ((i % ?) + 1), ?, i, CASE WHEN i % 2 = 1 THEN ? ELSE x'' END,
			'the agent wrote w' || (i % 5000) || ' then word' || i || ' while '
				|| CASE WHEN i % 10 = 0 THEN 'login' ELSE 'other' END || ' wx' || (i % 997) || ' works',
			CASE WHEN i % 2 = 1 THEN 'tu_1' ELSE '' END, i * 1000000, i * 1000000 FROM n`,
		largeItems, largeSessions, owner.ID, encoded(t, "tu_1", strings.Repeat("output ", 100)))
	require.NoError(t, err)
	require.NoError(t, tx.Commit())
	t.Logf("filled in %s", time.Since(filled))
	index := sqlite.New(db)

	measure := func(t *testing.T) {
		for _, query := range []string{"login", "the agent", "w", "wo", "word123", "nowhere"} {
			start := time.Now()
			hits, err := index.Search(t.Context(), owner.ID, query, search.MaxLimit)
			took := time.Since(start)

			require.NoError(t, err, query)
			assert.Less(t, took, largeBudget, "query %q", query)
			for _, id := range itemIDs(hits) {
				n, err := strconv.Atoi(strings.TrimPrefix(id, "itm_"))
				require.NoError(t, err)
				assert.Zero(t, n%2, "query %q found %s, of a sub-agent", query, id)
			}
			t.Logf("%q: %d hits in %s", query, len(hits), took)
		}
	}
	t.Run("agents kept", measure)
	_, err = db.ExecContext(t.Context(), `UPDATE items SET agent_id = '';
		INSERT INTO items_agent_pending (session_id, user_id) SELECT id, user_id FROM sessions`)
	require.NoError(t, err)
	t.Run("agents pending", measure)
}

const (
	manySessions = 8_500
	manyPaths    = 200_000
	manyProjects = 50
	// manyBudget is the longest a search of many paths may take. It answers in tens of milliseconds;
	// ranking every path holding a word, or reading every session of a project, takes seconds.
	manyBudget = 250 * time.Millisecond
)

// The search stays fast with many touched paths, at the scale of a user of years: for a word or
// the beginning of a word in every path, in every project name or in the folders above the
// sessions, a name of one file and a word of none.
func TestSearchStaysFastWithManyPathsOnALargeIndex(t *testing.T) {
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
		INSERT INTO sessions (id, user_id, machine_id, kind, title, state, cwd, settings, archived,
			created_at, updated_at)
		SELECT 'ses_' || i, ?, '', 'claude_code', 'session ' || i, 0,
			'/Users/someone/Documents/development/repo' || (i % ?)
				|| CASE WHEN i % 4 = 0 THEN '/.claude/worktrees/w' || i ELSE '' END,
			x'', i % 3 = 0, i * 1000000000, i * 1000000000 FROM n`, manySessions, owner.ID, manyProjects)
	require.NoError(t, err)
	_, err = tx.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO session_paths (session_id, user_id, path)
		SELECT 'ses_' || ((i % ?) + 1), ?, CASE WHEN i % 10 = 0
			THEN '/Users/someone/Documents/development/lib' || (i % 40) || '/src/file' || i || '.go'
			ELSE 'internal/pkg' || (i % 300) || '/file' || i || '.go' END
		FROM n`, manyPaths, manySessions, owner.ID)
	require.NoError(t, err)
	_, err = tx.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < ? - 1)
		INSERT INTO projects (id, user_id, name, remote, folder, created_at, updated_at)
		SELECT 'prj_' || i, ?, 'project' || i, '', '/Users/someone/Documents/development/repo' || i, 0, 0
		FROM n`, manyProjects, owner.ID)
	require.NoError(t, err)
	require.NoError(t, tx.Commit())
	t.Logf("filled in %s", time.Since(filled))
	index := sqlite.New(db)

	for _, query := range []string{
		"internal", "in", "go", "someone", "users", "de", "development", "pro", "project7", "file12345.go", "nowhere",
	} {
		start := time.Now()
		hits, err := index.Search(t.Context(), owner.ID, query, search.MaxLimit)
		took := time.Since(start)

		require.NoError(t, err, query)
		assert.Less(t, took, manyBudget, "query %q", query)
		t.Logf("%q: %d hits in %s", query, len(hits), took)
	}
}
