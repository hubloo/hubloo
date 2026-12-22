package sqlite_test

import (
	"database/sql"
	"strings"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	"github.com/hubloo/hubloo/internal/session/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	sessiontest.Run(t, func(t *testing.T) sessiontest.Repositories {
		db := sqlitetest.Open(t)
		return sessiontest.Repositories{
			Users: usersqlite.New(db), Sessions: sqlite.New(db), ReadCursors: sqlite.NewReadCursors(db),
		}
	})
}

// setUp returns a database, its session repository and its default user.
func setUp(t *testing.T) (*sql.DB, session.SessionRepository, string) {
	t.Helper()
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	return db, sqlite.New(db), owner.ID
}

// search returns the sessions of a user whose title matches query.
func search(t *testing.T, db *sql.DB, userID, query string) []string {
	t.Helper()
	rows, err := db.QueryContext(t.Context(), `SELECT s.id FROM sessions_search
		JOIN sessions s ON s.rid = sessions_search.rowid
		WHERE sessions_search MATCH ? AND sessions_search.user_id = ?`, query, userID)
	require.NoError(t, err)
	defer func() { _ = rows.Close() }()
	var ids []string
	for rows.Next() {
		var sessionID string
		require.NoError(t, rows.Scan(&sessionID))
		ids = append(ids, sessionID)
	}
	require.NoError(t, rows.Err())
	return ids
}

func TestTheSearchIndexFollowsTheTitles(t *testing.T) {
	db, repo, owner := setUp(t)
	s := sessiontest.Full()
	s.Title = "Réparer la connexion"
	require.NoError(t, repo.Create(t.Context(), owner, s))

	assert.Equal(t, []string{s.GetId()}, search(t, db, owner, "reparer"))

	s.Title = "Migrate the billing"
	require.NoError(t, repo.Update(t.Context(), owner, s))

	assert.Empty(t, search(t, db, owner, "reparer"))
	assert.Equal(t, []string{s.GetId()}, search(t, db, owner, "billing"))
	assert.Empty(t, search(t, db, "usr_other", "billing"))
	var check string
	require.NoError(t, db.QueryRowContext(t.Context(),
		"INSERT INTO sessions_search (sessions_search, rank) VALUES ('integrity-check', 1) RETURNING 'ok'").Scan(&check))
}

func TestACorruptRecordIsAnError(t *testing.T) {
	db, repo, owner := setUp(t)
	s := sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, s))

	_, err := db.ExecContext(t.Context(), "UPDATE sessions SET settings = x'ff'")
	require.NoError(t, err)
	_, err = repo.Get(t.Context(), owner, s.GetId())
	require.ErrorContains(t, err, "decode the settings")
	_, err = repo.List(t.Context(), owner, true)
	require.ErrorContains(t, err, "decode the settings")
	_, _, err = repo.ListPage(t.Context(), owner, session.Page{})
	require.ErrorContains(t, err, "decode the settings")

	for name, pending := range map[string]string{"truncated": "x'05'", "not a request": "x'01ff'"} {
		t.Run(name, func(t *testing.T) {
			_, err := db.ExecContext(t.Context(), "UPDATE sessions SET settings = x'', pending_permissions = "+pending)
			require.NoError(t, err)
			_, err = repo.Get(t.Context(), owner, s.GetId())
			require.ErrorContains(t, err, "decode the pending permissions")
		})
	}

	_, err = db.ExecContext(t.Context(), "UPDATE sessions SET pending_permissions = NULL, failure = x'ff'")
	require.NoError(t, err)
	_, err = repo.Get(t.Context(), owner, s.GetId())
	require.ErrorContains(t, err, "decode the failure")
}

func TestAnEmptyPendingPermissionIsKept(t *testing.T) {
	_, repo, owner := setUp(t)
	s := &hubloov1.Session{PendingPermissions: []*hubloov1.PermissionRequest{{}, {RequestId: "req_2"}}}
	require.NoError(t, repo.Create(t.Context(), owner, s))

	got, err := repo.Get(t.Context(), owner, s.GetId())

	require.NoError(t, err)
	require.Len(t, got.GetPendingPermissions(), 2)
	assert.Equal(t, "req_2", got.GetPendingPermissions()[1].GetRequestId())
}

func TestFailuresOfTheDatabaseAreReturned(t *testing.T) {
	db, repo, owner := setUp(t)
	s := sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, s))
	require.NoError(t, db.Close())

	require.Error(t, repo.Create(t.Context(), owner, sessiontest.Full()))
	_, err := repo.Get(t.Context(), owner, s.GetId())
	require.Error(t, err)
	_, err = repo.List(t.Context(), owner, true)
	require.Error(t, err)
	require.Error(t, repo.Update(t.Context(), owner, s))
	require.Error(t, repo.SetExecutorSessionID(t.Context(), owner, s.GetId(), "x"))
	_, _, err = repo.ExecutorSessionID(t.Context(), owner, s.GetId())
	require.Error(t, err)
	_, _, err = repo.ListPage(t.Context(), owner, session.Page{})
	require.Error(t, err)
	_, err = repo.ConversationHeldByOthers(t.Context(), owner, "x")
	require.ErrorContains(t, err, "look up the conversations of the other users")
	_, err = repo.OfTasks(t.Context(), owner, []string{"tsk_1"})
	require.ErrorContains(t, err, "list the sessions of the tasks")
	require.ErrorContains(t, sqlite.NewReadCursors(db).Read(t.Context(), owner, s.GetId(), 1), "move the read cursor")
}

func TestCreateFailsWhenTheParentCannotBeRead(t *testing.T) {
	db, repo, owner := setUp(t)
	_, err := db.ExecContext(t.Context(), "ALTER TABLE sessions RENAME TO gone")
	require.NoError(t, err)
	s := sessiontest.Full()
	s.ParentSessionId = "ses_1"

	require.ErrorContains(t, repo.Create(t.Context(), owner, s), "parent session")
}

func TestCreateFailsWithoutItsTable(t *testing.T) {
	db, repo, owner := setUp(t)
	_, err := db.ExecContext(t.Context(), "ALTER TABLE sessions RENAME TO gone")
	require.NoError(t, err)

	require.ErrorContains(t, repo.Create(t.Context(), owner, sessiontest.Full()), "create a session")
}

// Every page of the list reads its sessions in order from an index, with the archived ones or
// without them, rather than sort every session of the user.
func TestThePagesOfTheListReadAnIndexInOrder(t *testing.T) {
	db, _, owner := setUp(t)
	after := time.Unix(0, 1)
	for _, c := range []struct {
		page  session.Page
		index string
	}{
		{session.Page{IncludeArchived: true}, "sessions_by_update"},
		{session.Page{IncludeArchived: true, AfterID: "ses_1", AfterUpdateTime: after}, "sessions_by_update"},
		{session.Page{}, "sessions_by_user"},
		{session.Page{AfterID: "ses_1", AfterUpdateTime: after}, "sessions_by_user"},
	} {
		query, args := sqlite.ListQuery(owner, c.page)
		rows, err := db.QueryContext(t.Context(), "EXPLAIN QUERY PLAN "+query+" LIMIT 10", args...)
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
		assert.Contains(t, joined, "USING INDEX "+c.index, "%+v", c.page)
		assert.NotContains(t, joined, "TEMP B-TREE", "%+v", c.page)
		if c.page.AfterID != "" {
			assert.Contains(t, joined, "(updated_at,id)<(?,?)", "%+v", c.page)
		}
	}
}

// The question of the import, asked for every conversation of the history, looks each user up in
// the indexes that start with them, never reads every session.
func TestTheConversationsOfTheOtherUsersAreLookedUpInTheirIndexes(t *testing.T) {
	db, _, owner := setUp(t)

	rows, err := db.QueryContext(t.Context(), "EXPLAIN QUERY PLAN "+sqlite.HeldByOthers, owner, "claude-1", owner, "claude-1")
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
	assert.Contains(t, joined, "SEARCH s USING INDEX sessions_by_executor (user_id=? AND executor_session_id=?)", joined)
	assert.Contains(t, joined, "SEARCH d USING PRIMARY KEY (user_id=? AND executor_session_id=?)", joined)
	assert.NotContains(t, joined, "SCAN s", joined)
	assert.NotContains(t, joined, "SCAN d", joined)
}

func TestModuleProvidesTheRepository(t *testing.T) {
	var repo session.SessionRepository
	var cursors session.ReadCursorRepository
	fxtest.New(t, fx.Supply(sqlitetest.Open(t), zerolog.Nop()), sqlite.Module, fx.Populate(&repo, &cursors)).
		RequireStart().RequireStop()

	assert.NotNil(t, repo)
}
