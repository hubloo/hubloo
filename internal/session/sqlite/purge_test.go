package sqlite_test

import (
	"bytes"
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
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	"github.com/hubloo/hubloo/internal/session/sqlite"
)

// count returns the number of rows a query counts.
func count(t *testing.T, db *sql.DB, query string, args ...any) int {
	t.Helper()
	var n int
	require.NoError(t, db.QueryRowContext(t.Context(), query, args...).Scan(&n))
	return n
}

// indexed tells whether a word is written anywhere in the pages of the search index of the items.
func indexed(t *testing.T, db *sql.DB, word string) bool {
	t.Helper()
	rows, err := db.QueryContext(t.Context(), "SELECT block FROM items_search_data")
	require.NoError(t, err)
	defer func() { _ = rows.Close() }()
	found := false
	for rows.Next() {
		var block []byte
		require.NoError(t, rows.Scan(&block))
		found = found || bytes.Contains(block, []byte(word))
	}
	require.NoError(t, rows.Err())
	return found
}

// toolCall returns an item of a session reading a file.
func toolCall(sessionID, path string) *hubloov1.Item {
	return &hubloov1.Item{SessionId: sessionID, Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
		Name: "Read", InputJson: `{"file_path":"` + path + `"}`,
	}}}
}

func TestADeletedSessionIsHiddenAtOnceAndPurgedInTheBackground(t *testing.T) {
	db, repo, owner := setUp(t)
	items := itemsqlite.New(db, zerolog.Nop())
	parent, child, kept := sessiontest.Full(), sessiontest.Full(), sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, parent))
	child.ParentSessionId = parent.GetId()
	require.NoError(t, repo.Create(t.Context(), owner, child))
	require.NoError(t, repo.Create(t.Context(), owner, kept))
	for _, sessionID := range []string{parent.GetId(), child.GetId(), kept.GetId()} {
		require.NoError(t, items.Upsert(t.Context(), owner, itemtest.Text(sessionID, "words of "+sessionID)))
		require.NoError(t, items.Upsert(t.Context(), owner, toolCall(sessionID, "/work/"+sessionID+".go")))
	}
	secret := itemtest.Text(child.GetId(), "the zzsecretwordzz of the user")
	require.NoError(t, items.Upsert(t.Context(), owner, secret))
	require.True(t, indexed(t, db, "secretword"))

	deleted, err := repo.Delete(t.Context(), owner, parent.GetId())

	require.NoError(t, err)
	assert.ElementsMatch(t, []string{parent.GetId(), child.GetId()}, deleted)
	_, err = items.Get(t.Context(), owner, secret.GetId())
	require.ErrorIs(t, err, item.ErrNotFound, "an item of a session deleted is gone at once")
	list, err := repo.List(t.Context(), owner, true)
	require.NoError(t, err)
	assert.Len(t, list, 1)
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM sessions WHERE deleted = 1 AND title = '' AND settings = x'' AND id = ?",
		parent.GetId()), "a session deleted keeps nothing of the user but its items and paths")
	assert.Equal(t, 7, count(t, db, "SELECT count(*) FROM items"), "the purge removes the items")

	changed, err := sqlite.Purge(t.Context(), db)

	require.NoError(t, err)
	assert.Positive(t, changed)
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM sessions"))
	assert.Equal(t, 2, count(t, db, "SELECT count(*) FROM items WHERE session_id = ?", kept.GetId()))
	assert.Equal(t, 2, count(t, db, "SELECT count(*) FROM items"))
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM session_paths"))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM sessions WHERE purge = 1"))
	assert.False(t, indexed(t, db, "secretword"), "the search index overwrites what it removes")
	for _, index := range []string{"items_search", "session_paths_search", "sessions_search"} {
		_, err := db.ExecContext(t.Context(), "INSERT INTO "+index+" ("+index+", rank) VALUES ('integrity-check', 1)")
		require.NoError(t, err, index)
	}
	changed, err = sqlite.Purge(t.Context(), db)
	require.NoError(t, err)
	assert.Zero(t, changed)
}

func TestTheItemsAClearHidesArePurgedAndTheNextOnesKept(t *testing.T) {
	db, repo, owner := setUp(t)
	items := itemtest.Text
	store := itemsqlite.New(db, zerolog.Nop())
	s := sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, s))
	for _, text := range []string{"one", "two", "three"} {
		require.NoError(t, store.Upsert(t.Context(), owner, items(s.GetId(), text)))
	}
	require.NoError(t, store.Upsert(t.Context(), owner, toolCall(s.GetId(), "/work/gone.go")))

	require.NoError(t, store.Clear(t.Context(), owner, s.GetId()))
	next := items(s.GetId(), "four")
	require.NoError(t, store.Upsert(t.Context(), owner, next))
	changed, err := sqlite.Purge(t.Context(), db)

	require.NoError(t, err)
	assert.Positive(t, changed)
	assert.Equal(t, int64(5), next.GetPosition())
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM items"))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM session_paths"))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM cleared_paths"))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM sessions WHERE purge = 1"))
	page, _, err := store.ListPage(t.Context(), owner, s.GetId(), 0, 10)
	require.NoError(t, err)
	require.Len(t, page, 1)
	assert.Equal(t, next.GetId(), page[0].GetId())
}

func TestAPurgeBatchRemovesAtMostItsLimit(t *testing.T) {
	db, repo, owner := setUp(t)
	store := itemsqlite.New(db, zerolog.Nop())
	s := sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, s))
	for range 5 {
		require.NoError(t, store.Upsert(t.Context(), owner, itemtest.Text(s.GetId(), "x")))
	}
	_, err := repo.Delete(t.Context(), owner, s.GetId())
	require.NoError(t, err)

	var batches []int64
	for {
		changed, err := sqlite.PurgeBatch(t.Context(), db, 2)
		require.NoError(t, err)
		if changed == 0 {
			break
		}
		batches = append(batches, changed)
	}

	assert.Equal(t, []int64{2, 2, 1, 1}, batches, "the items two by two, then the session")
	assert.Zero(t, count(t, db, "SELECT count(*) FROM sessions"))
}

func TestThePurgeStopsAtTheFirstFailure(t *testing.T) {
	db, repo, owner := setUp(t)
	s := sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, s))
	require.NoError(t, itemsqlite.New(db, zerolog.Nop()).Upsert(t.Context(), owner, itemtest.Text(s.GetId(), "x")))
	_, err := repo.Delete(t.Context(), owner, s.GetId())
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "CREATE TRIGGER refuse BEFORE DELETE ON items BEGIN SELECT RAISE(ABORT, 'refused'); END")
	require.NoError(t, err)

	_, err = sqlite.Purge(t.Context(), db)
	require.ErrorContains(t, err, "purge the sessions")

	_, err = db.ExecContext(t.Context(), "DROP TRIGGER refuse")
	require.NoError(t, err)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	_, err = sqlite.Purge(ctx, db)
	require.ErrorIs(t, err, context.Canceled)
	require.NoError(t, db.Close())
	_, err = sqlite.Purge(t.Context(), db)
	require.ErrorContains(t, err, "look for sessions to purge")
}

func TestTheModulePurgesInTheBackground(t *testing.T) {
	db, repo, owner := setUp(t)
	s := sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, s))
	require.NoError(t, itemsqlite.New(db, zerolog.Nop()).Upsert(t.Context(), owner, itemtest.Text(s.GetId(), "x")))
	_, err := repo.Delete(t.Context(), owner, s.GetId())
	require.NoError(t, err)

	app := fxtest.New(t, fx.Supply(db, zerolog.Nop()), sqlite.Module)
	app.RequireStart()
	defer app.RequireStop()

	assert.Eventually(t, func() bool {
		return count(t, db, "SELECT count(*) FROM sessions") == 0
	}, 5*time.Second, 10*time.Millisecond)
}
