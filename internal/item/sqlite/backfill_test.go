package sqlite_test

import (
	"context"
	"database/sql"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/item/itemtest"
	"github.com/hubloo/hubloo/internal/item/sqlite"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
)

func toolCall(sessionID, tool, input string) *hubloov1.Item {
	return &hubloov1.Item{SessionId: sessionID, Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
		Name: tool, InputJson: input,
	}}}
}

// paths returns the touched paths kept for a session.
func paths(t *testing.T, db *sql.DB, sessionID string) []string {
	t.Helper()
	rows, err := db.QueryContext(t.Context(), "SELECT path FROM session_paths WHERE session_id = ? ORDER BY path", sessionID)
	require.NoError(t, err)
	defer func() { _ = rows.Close() }()
	var found []string
	for rows.Next() {
		var path string
		require.NoError(t, rows.Scan(&path))
		found = append(found, path)
	}
	require.NoError(t, rows.Err())
	return found
}

func pending(t *testing.T, db *sql.DB) int {
	t.Helper()
	var count int
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT count(*) FROM session_paths_pending").Scan(&count))
	return count
}

// forgetPaths puts a session back as the migration left it: its items stored, its paths not yet.
func forgetPaths(t *testing.T, db *sql.DB, owner, sessionID string) {
	t.Helper()
	_, err := db.ExecContext(t.Context(), "DELETE FROM session_paths WHERE session_id = ?", sessionID)
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "INSERT INTO session_paths_pending (session_id, user_id) VALUES (?, ?)",
		sessionID, owner)
	require.NoError(t, err)
}

func TestUpsertKeepsEachTouchedPathOnce(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	read := toolCall(sessionID, "Read", `{"file_path":"/app/b.go"}`)
	require.NoError(t, repo.Upsert(t.Context(), owner, read))
	require.NoError(t, repo.Upsert(t.Context(), owner, read))
	require.NoError(t, repo.Upsert(t.Context(), owner, toolCall(sessionID, "Edit", `{"file_path":"/app/a.go"}`)))
	require.NoError(t, repo.Upsert(t.Context(), owner, toolCall(sessionID, "Read", `{"file_path":"/app/b.go"}`)))
	require.NoError(t, repo.Upsert(t.Context(), owner, itemtest.Text(sessionID, "/app/c.go")))

	assert.Equal(t, []string{"/app/a.go", "/app/b.go"}, paths(t, db, sessionID))
}

func TestUpsertKeepsAPathInsideTheFolderOfTheSessionRelativeToIt(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	for _, path := range []string{
		"/Users/me/code/app/internal/a.go", "/Users/me/code/application/b.go", "/Users/me/code/app", "/etc/hosts", "rel/c.go",
	} {
		require.NoError(t, repo.Upsert(t.Context(), owner, toolCall(sessionID, "Read", `{"file_path":"`+path+`"}`)))
	}

	assert.Equal(t,
		[]string{"/Users/me/code/app", "/Users/me/code/application/b.go", "/etc/hosts", "internal/a.go", "rel/c.go"},
		paths(t, db, sessionID))
}

func TestClearForgetsTheTouchedPaths(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	require.NoError(t, repo.Upsert(t.Context(), owner, toolCall(sessionID, "Read", `{"file_path":"/app/b.go"}`)))
	forgetPaths(t, db, owner, sessionID)
	require.NoError(t, repo.Upsert(t.Context(), owner, toolCall(sessionID, "Read", `{"file_path":"/app/a.go"}`)))

	require.NoError(t, repo.Clear(t.Context(), owner, sessionID))

	assert.Zero(t, pending(t, db))
	_, err := sessionsqlite.Purge(t.Context(), db, zerolog.Nop())
	require.NoError(t, err)
	assert.Empty(t, paths(t, db, sessionID))
}

func TestAPathTouchedAgainAfterAClearIsKept(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	require.NoError(t, repo.Upsert(t.Context(), owner, toolCall(sessionID, "Read", `{"file_path":"/app/a.go"}`)))
	require.NoError(t, repo.Upsert(t.Context(), owner, toolCall(sessionID, "Read", `{"file_path":"/app/b.go"}`)))

	require.NoError(t, repo.Clear(t.Context(), owner, sessionID))
	require.NoError(t, repo.Upsert(t.Context(), owner, toolCall(sessionID, "Read", `{"file_path":"/app/a.go"}`)))
	_, err := sessionsqlite.Purge(t.Context(), db, zerolog.Nop())
	require.NoError(t, err)

	assert.Equal(t, []string{"/app/a.go"}, paths(t, db, sessionID))
}

func TestBackfillPathsKeepsThePathsOfThePendingSessions(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	for _, it := range []*hubloov1.Item{
		toolCall(sessionID, "Read", `{"file_path":"/app/read.go"}`),
		toolCall(sessionID, "Write", `{"file_path":"/app/written.go"}`),
		toolCall(sessionID, "Read", `{"file_path":"/app/read.go"}`),
		toolCall(sessionID, "Bash", `{"command":"ls"}`),
		itemtest.Text(sessionID, "hello"),
	} {
		require.NoError(t, repo.Upsert(t.Context(), owner, it))
	}
	_, err := db.ExecContext(t.Context(), `INSERT INTO items (id, session_id, user_id, position, content, text, created_at, updated_at)
		VALUES ('itm_broken', ?, ?, 99, x'ffff', '', 0, 0)`, sessionID, owner)
	require.NoError(t, err)
	forgetPaths(t, db, owner, sessionID)

	done, err := sqlite.BackfillPaths(t.Context(), db)

	require.NoError(t, err)
	assert.Equal(t, 1, done)
	assert.Equal(t, []string{"/app/read.go", "/app/written.go"}, paths(t, db, sessionID))
	assert.Zero(t, pending(t, db))
	var found int
	require.NoError(t, db.QueryRowContext(t.Context(),
		"SELECT count(*) FROM session_paths_search WHERE session_paths_search MATCH 'written'").Scan(&found))
	assert.Equal(t, 1, found, "the search index follows the backfill")

	done, err = sqlite.BackfillPaths(t.Context(), db)

	require.NoError(t, err)
	assert.Zero(t, done, "nothing is left to backfill")
}

func TestBackfillPathsStopsWhenCancelled(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	require.NoError(t, repo.Upsert(t.Context(), owner, toolCall(sessionID, "Read", `{"file_path":"/app/a.go"}`)))
	forgetPaths(t, db, owner, sessionID)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	done, err := sqlite.BackfillPaths(ctx, db)

	require.ErrorIs(t, err, context.Canceled)
	assert.Zero(t, done)
	assert.Equal(t, 1, pending(t, db), "what is not done stays pending")
}

func TestBackfillPathsReturnsTheFailuresOfTheDatabase(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	require.NoError(t, repo.Upsert(t.Context(), owner, toolCall(sessionID, "Read", `{"file_path":"/app/a.go"}`)))
	forgetPaths(t, db, owner, sessionID)
	require.NoError(t, db.Close())

	_, err := sqlite.BackfillPaths(t.Context(), db)

	require.ErrorContains(t, err, "backfill")
}

func TestTheModuleBackfillsThePathsOnceStarted(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	require.NoError(t, repo.Upsert(t.Context(), owner, toolCall(sessionID, "Read", `{"file_path":"/app/a.go"}`)))
	forgetPaths(t, db, owner, sessionID)
	var started item.ItemRepository
	app := fxtest.New(t, fx.Supply(db, zerolog.Nop()), sqlite.Module, fx.Populate(&started)).RequireStart()

	require.Eventually(t, func() bool { return pending(t, db) == 0 }, 5*time.Second, 10*time.Millisecond)
	app.RequireStop()

	assert.Equal(t, []string{"/app/a.go"}, paths(t, db, sessionID))
}
