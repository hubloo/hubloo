package sqlite_test

import (
	"bytes"
	"context"
	"database/sql"
	"strconv"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/item/itemtest"
	"github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
)

// forgetAgents puts a session back as the migration left it: its items stored, their agents not
// kept yet.
func forgetAgents(t *testing.T, db *sql.DB, owner, sessionID string) {
	t.Helper()
	_, err := db.ExecContext(t.Context(), "UPDATE items SET agent_id = '' WHERE session_id = ?", sessionID)
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "INSERT INTO items_agent_pending (session_id, user_id) VALUES (?, ?)",
		sessionID, owner)
	require.NoError(t, err)
}

func agentsPending(t *testing.T, db *sql.DB) int {
	t.Helper()
	var count int
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT count(*) FROM items_agent_pending").Scan(&count))
	return count
}

// storeImported stores the items of an imported session: main of the session's own agent, then
// sub of the sub-agent toolu_1, and returns their identifiers in order.
func storeImported(t *testing.T, repo item.ItemRepository, owner, sessionID string, main, sub int) (mains, subs []string) {
	t.Helper()
	for i := range main {
		it := itemtest.Text(sessionID, "main "+strconv.Itoa(i))
		require.NoError(t, repo.Upsert(t.Context(), owner, it))
		mains = append(mains, it.GetId())
	}
	for i := range sub {
		it := itemtest.Agent(sessionID, "toolu_1", "sub "+strconv.Itoa(i))
		require.NoError(t, repo.Upsert(t.Context(), owner, it))
		subs = append(subs, it.GetId())
	}
	return mains, subs
}

func pageIDs(t *testing.T, repo item.ItemRepository, owner, sessionID, agent string, before int64, limit int) ([]string, bool) {
	t.Helper()
	page, more, err := repo.ListAgentPage(t.Context(), owner, sessionID, agent, before, limit)
	require.NoError(t, err)
	found := make([]string, 0, len(page))
	for _, it := range page {
		found = append(found, it.GetId())
	}
	return found, more
}

// The pages of one agent of a session whose agents are not kept yet read its items by their
// content, the same as once they are kept.
func TestThePagesOfAnAgentAreRightBeforeTheBackfill(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	mains, subs := storeImported(t, repo, owner, sessionID, 5, 40)
	forgetAgents(t, db, owner, sessionID)

	for _, backfilled := range []bool{false, true} {
		if backfilled {
			_, err := sqlite.BackfillAgents(t.Context(), db)
			require.NoError(t, err)
		}
		last, more := pageIDs(t, repo, owner, sessionID, "", 0, 3)
		assert.Equal(t, mains[2:], last, "backfilled %v", backfilled)
		assert.True(t, more)
		page, _, err := repo.ListAgentPage(t.Context(), owner, sessionID, "", 0, 3)
		require.NoError(t, err)
		first, more := pageIDs(t, repo, owner, sessionID, "", page[0].GetPosition(), 3)
		assert.Equal(t, mains[:2], first)
		assert.False(t, more, "backfilled %v", backfilled)
		sub, more := pageIDs(t, repo, owner, sessionID, "toolu_1", 0, 40)
		assert.Equal(t, subs, sub)
		assert.False(t, more)
	}
}

func TestBackfillAgentsKeepsTheAgentsOfThePendingSessions(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	// More items than a batch reads, so the backfill goes through several.
	_, subs := storeImported(t, repo, owner, sessionID, 300, 1_000)
	_, err := db.ExecContext(t.Context(), `INSERT INTO items (id, session_id, user_id, position, content, text, created_at, updated_at)
		VALUES ('itm_broken', ?, ?, 9999, x'ffff', '', 0, 0)`, sessionID, owner)
	require.NoError(t, err)
	forgetAgents(t, db, owner, sessionID)

	done, err := sqlite.BackfillAgents(t.Context(), db)

	require.NoError(t, err)
	assert.Equal(t, 1, done)
	assert.Zero(t, agentsPending(t, db))
	var kept int
	require.NoError(t, db.QueryRowContext(t.Context(),
		"SELECT count(*) FROM items WHERE session_id = ? AND agent_id = 'toolu_1'", sessionID).Scan(&kept))
	assert.Equal(t, len(subs), kept)
	var main int
	require.NoError(t, db.QueryRowContext(t.Context(),
		"SELECT count(*) FROM items WHERE session_id = ? AND agent_id = ''", sessionID).Scan(&main))
	assert.Equal(t, 301, main, "an item that does not decode keeps the session's own agent")

	done, err = sqlite.BackfillAgents(t.Context(), db)

	require.NoError(t, err)
	assert.Zero(t, done, "nothing is left to backfill")
}

func TestBackfillAgentsTakesASessionWithoutItemsOffTheList(t *testing.T) {
	db, _, owner, sessionID := setUp(t)
	forgetAgents(t, db, owner, sessionID)

	done, err := sqlite.BackfillAgents(t.Context(), db)

	require.NoError(t, err)
	assert.Equal(t, 1, done)
	assert.Zero(t, agentsPending(t, db))
}

func TestBackfillAgentsStopsWhenCancelled(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	storeImported(t, repo, owner, sessionID, 1, 1)
	forgetAgents(t, db, owner, sessionID)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	done, err := sqlite.BackfillAgents(ctx, db)

	require.ErrorIs(t, err, context.Canceled)
	assert.Zero(t, done)
	assert.Equal(t, 1, agentsPending(t, db), "what is not done stays pending")
}

func TestBackfillAgentsReturnsTheFailuresOfTheDatabase(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	storeImported(t, repo, owner, sessionID, 1, 1)
	forgetAgents(t, db, owner, sessionID)
	_, err := db.ExecContext(t.Context(), `CREATE TRIGGER refuse_agents BEFORE UPDATE OF agent_id ON items
		BEGIN SELECT RAISE(ABORT, 'refused'); END`)
	require.NoError(t, err)

	_, err = sqlite.BackfillAgents(t.Context(), db)
	require.ErrorContains(t, err, "keep the agent of an item")
	assert.Equal(t, 1, agentsPending(t, db))

	_, err = db.ExecContext(t.Context(), "ALTER TABLE items RENAME TO gone")
	require.NoError(t, err)
	_, err = sqlite.BackfillAgents(t.Context(), db)
	require.ErrorContains(t, err, "read the items to backfill")
	require.NoError(t, db.Close())
	_, err = sqlite.BackfillAgents(t.Context(), db)
	require.ErrorContains(t, err, "find a session to backfill")
}

func TestTheModuleBackfillsTheAgentsOnceStarted(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	storeImported(t, repo, owner, sessionID, 1, 1)
	forgetAgents(t, db, owner, sessionID)
	var started item.ItemRepository
	app := fxtest.New(t, fx.Supply(db, zerolog.Nop()), sqlite.Module, fx.Populate(&started)).RequireStart()

	require.Eventually(t, func() bool { return agentsPending(t, db) == 0 }, 5*time.Second, 10*time.Millisecond)
	app.RequireStop()

	sub, _ := pageIDs(t, repo, owner, sessionID, "toolu_1", 0, 0)
	assert.Len(t, sub, 1)
}

// A page of one agent is served even when the session cannot be marked for the backfill: the mark
// only hastens it.
func TestAPageOfAnAgentIsServedWhenTheBackfillCannotBeHastened(t *testing.T) {
	db, _, owner, sessionID := setUp(t)
	var logged bytes.Buffer
	repo := sqlite.NewLogged(db, zerolog.New(&logged))
	_, subs := storeImported(t, repo, owner, sessionID, 1, 2)
	forgetAgents(t, db, owner, sessionID)
	_, err := db.ExecContext(t.Context(), `CREATE TRIGGER refuse_marks BEFORE UPDATE ON items_agent_pending
		BEGIN SELECT RAISE(ABORT, 'refused'); END`)
	require.NoError(t, err)

	sub, more := pageIDs(t, repo, owner, sessionID, "toolu_1", 0, 10)

	assert.Equal(t, subs, sub)
	assert.False(t, more)
	assert.Contains(t, logged.String(), "hasten the backfill of the agents of the session")
	assert.Contains(t, logged.String(), sessionID)
}

// A session whose page of one agent is read while it waits is backfilled before the others, those
// updated last first: until then each of its pages reads every item of the session.
func TestBackfillAgentsTakesTheSessionsReadFirst(t *testing.T) {
	db, repo, owner, read := setUp(t)
	storeImported(t, repo, owner, read, 1, 1)
	forgetAgents(t, db, owner, read)
	recent := sessiontest.Full()
	require.NoError(t, sessionsqlite.New(db).Create(t.Context(), owner, recent))
	_, err := db.ExecContext(t.Context(), "UPDATE sessions SET updated_at = updated_at + 1000000000 WHERE id = ?",
		recent.GetId())
	require.NoError(t, err)
	storeImported(t, repo, owner, recent.GetId(), 1, 1)
	forgetAgents(t, db, owner, recent.GetId())

	next, _, err := sqlite.NextAgentsPending(t.Context(), db)
	require.NoError(t, err)
	assert.Equal(t, recent.GetId(), next, "the session updated last")
	_, _, err = repo.ListPage(t.Context(), owner, read, 0, 10)
	require.NoError(t, err)
	next, _, err = sqlite.NextAgentsPending(t.Context(), db)
	require.NoError(t, err)
	assert.Equal(t, recent.GetId(), next, "a page of every agent reads the index")

	for range 2 {
		sub, _ := pageIDs(t, repo, owner, read, "toolu_1", 0, 10)
		assert.Len(t, sub, 1)
	}

	next, _, err = sqlite.NextAgentsPending(t.Context(), db)
	require.NoError(t, err)
	assert.Equal(t, read, next)
}
