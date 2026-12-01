package sqlite_test

import (
	"database/sql"
	"errors"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/item/itemtest"
	"github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	itemtest.Run(t, func(t *testing.T) itemtest.Repositories {
		db := sqlitetest.Open(t)
		return itemtest.Repositories{Users: usersqlite.New(db), Sessions: sessionsqlite.New(db), Items: sqlite.New(db, zerolog.Nop())}
	})
}

// setUp returns a database, its item repository, its default user and a session of that user.
func setUp(t *testing.T) (*sql.DB, item.ItemRepository, string, string) {
	t.Helper()
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	s := sessiontest.Full()
	require.NoError(t, sessionsqlite.New(db).Create(t.Context(), owner.ID, s))
	return db, sqlite.New(db, zerolog.Nop()), owner.ID, s.GetId()
}

// search returns the items of a user whose text matches query.
func search(t *testing.T, db *sql.DB, userID, query string) []string {
	t.Helper()
	rows, err := db.QueryContext(t.Context(), `SELECT i.id FROM items_search
		JOIN items i ON i.rid = items_search.rowid
		WHERE items_search MATCH ? AND items_search.user_id = ?`, query, userID)
	require.NoError(t, err)
	defer func() { _ = rows.Close() }()
	var ids []string
	for rows.Next() {
		var itemID string
		require.NoError(t, rows.Scan(&itemID))
		ids = append(ids, itemID)
	}
	require.NoError(t, rows.Err())
	return ids
}

func TestTheSearchIndexFollowsTheText(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	it := itemtest.Text(sessionID, "Le déploiement a échoué")
	require.NoError(t, repo.Upsert(t.Context(), owner, it))
	tool := &hubloov1.Item{SessionId: sessionID, Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
		FilePath: "/app/deploy.go", Output: "classified",
	}}}
	require.NoError(t, repo.Upsert(t.Context(), owner, tool))

	assert.Equal(t, []string{it.GetId()}, search(t, db, owner, "deploiement"))
	assert.Equal(t, []string{tool.GetId()}, search(t, db, owner, `"deploy.go"`))
	assert.Empty(t, search(t, db, owner, "classified"))
	assert.Empty(t, search(t, db, "usr_other", "deploiement"))

	it.Content = &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "Tout est réparé"}}
	require.NoError(t, repo.Upsert(t.Context(), owner, it))

	assert.Empty(t, search(t, db, owner, "deploiement"))
	assert.Equal(t, []string{it.GetId()}, search(t, db, owner, "repare"))
	_, err := db.ExecContext(t.Context(), "INSERT INTO items_search (items_search, rank) VALUES ('integrity-check', 1)")
	require.NoError(t, err)
}

func TestConcurrentItemsTakeTheNextPositions(t *testing.T) {
	_, repo, owner, sessionID := setUp(t)
	const writers = 20
	positions := make([]int64, writers)
	errs := make([]error, writers)
	var wg sync.WaitGroup
	for i := range writers {
		wg.Go(func() {
			it := itemtest.Text(sessionID, "x")
			errs[i] = repo.Upsert(t.Context(), owner, it)
			positions[i] = it.GetPosition()
		})
	}
	wg.Wait()

	require.NoError(t, errors.Join(errs...))
	slices.Sort(positions)
	for i, position := range positions {
		assert.Equal(t, int64(i+1), position)
	}
}

func TestACorruptRecordIsAnError(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	it := itemtest.Text(sessionID, "x")
	require.NoError(t, repo.Upsert(t.Context(), owner, it))
	_, err := db.ExecContext(t.Context(), "UPDATE items SET content = x'ff'")
	require.NoError(t, err)

	_, err = repo.Get(t.Context(), owner, it.GetId())
	require.ErrorContains(t, err, "decode the item")
	_, _, err = repo.ListPage(t.Context(), owner, sessionID, 0, 10)
	require.ErrorContains(t, err, "decode the item")
}

func TestAnEmptyItemIsStored(t *testing.T) {
	_, repo, owner, sessionID := setUp(t)
	it := &hubloov1.Item{SessionId: sessionID}

	require.NoError(t, repo.Upsert(t.Context(), owner, it))
	got, err := repo.Get(t.Context(), owner, it.GetId())

	require.NoError(t, err)
	itemtest.Equal(t, it, got)
}

func TestFailuresOfTheDatabaseAreReturned(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	it := itemtest.Text(sessionID, "x")
	require.NoError(t, repo.Upsert(t.Context(), owner, it))
	require.NoError(t, db.Close())

	require.Error(t, repo.Upsert(t.Context(), owner, it))
	_, err := repo.Get(t.Context(), owner, it.GetId())
	require.Error(t, err)
	_, _, err = repo.ListPage(t.Context(), owner, sessionID, 0, 10)
	require.Error(t, err)
	require.Error(t, repo.Clear(t.Context(), owner, sessionID))
}

func TestFailuresOfTheWritesAreReturned(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	it := itemtest.Text(sessionID, "x")
	require.NoError(t, repo.Upsert(t.Context(), owner, it))
	_, err := db.ExecContext(t.Context(), `CREATE TRIGGER refuse_updates BEFORE UPDATE ON items
		BEGIN SELECT RAISE(ABORT, 'refused'); END;
		CREATE TRIGGER refuse_inserts BEFORE INSERT ON items
		BEGIN SELECT RAISE(ABORT, 'refused'); END`)
	require.NoError(t, err)

	require.ErrorContains(t, repo.Upsert(t.Context(), owner, it), "update the item")
	require.ErrorContains(t, repo.Upsert(t.Context(), owner, itemtest.Text(sessionID, "y")), "add the item")
}

func TestFailuresOfTheReadsAreReturned(t *testing.T) {
	db, repo, owner, sessionID := setUp(t)
	known := itemtest.Text(sessionID, "x")
	require.NoError(t, repo.Upsert(t.Context(), owner, known))
	_, err := db.ExecContext(t.Context(), "ALTER TABLE items RENAME TO gone")
	require.NoError(t, err)

	require.ErrorContains(t, repo.Upsert(t.Context(), owner, known), "find the item")
	_, _, err = repo.ListPage(t.Context(), owner, sessionID, 0, 10)
	require.ErrorContains(t, err, "list the items")
	_, _, err = repo.ListAgentPage(t.Context(), owner, sessionID, "", 0, 10)
	require.ErrorContains(t, err, "list the items")
	require.ErrorContains(t, repo.Clear(t.Context(), owner, sessionID), "clear the session")
	_, err = db.ExecContext(t.Context(), "ALTER TABLE sessions RENAME TO gone_too")
	require.NoError(t, err)
	_, _, err = repo.ListPage(t.Context(), owner, sessionID, 0, 10)
	require.ErrorContains(t, err, "find the session")
	require.ErrorContains(t, repo.Clear(t.Context(), owner, sessionID), "clear the session")
}

// A page of one agent reads its items in order from items_by_agent, rather than skip those of the
// other agents; a page of every agent reads them from the positions of the session.
func TestThePagesReadAnIndexInOrder(t *testing.T) {
	db, _, owner, sessionID := setUp(t)
	agent := "toolu_1"
	for _, c := range []struct {
		agent  *string
		before int64
		index  string
	}{
		{&agent, 0, "items_by_agent"},
		{&agent, 40, "items_by_agent"},
		{new(string), 40, "items_by_agent"},
		{nil, 40, "sqlite_autoindex_items_2"},
	} {
		query, args := sqlite.PageQuery(owner, sessionID, c.agent, c.before, 0, 10)
		rows, err := db.QueryContext(t.Context(), "EXPLAIN QUERY PLAN "+query, args...)
		require.NoError(t, err)
		var plan []string
		for rows.Next() {
			var id, parent, unused int
			var detail string
			require.NoError(t, rows.Scan(&id, &parent, &unused, &detail))
			plan = append(plan, detail)
		}
		require.NoError(t, rows.Err())
		require.NoError(t, rows.Close())
		joined := strings.Join(plan, "\n")
		assert.Contains(t, joined, "USING INDEX "+c.index, joined)
		assert.NotContains(t, joined, "TEMP B-TREE", joined)
	}
}

func TestModuleProvidesTheRepository(t *testing.T) {
	var repo item.ItemRepository
	fxtest.New(t, fx.Supply(sqlitetest.Open(t), zerolog.Nop()), sqlite.Module, fx.Populate(&repo)).RequireStart().RequireStop()

	assert.NotNil(t, repo)
}
