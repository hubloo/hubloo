package sqlite_test

import (
	"testing"

	"github.com/rs/zerolog"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	projectsqlite "github.com/hubloo/hubloo/internal/project/sqlite"
	"github.com/hubloo/hubloo/internal/search"
	"github.com/hubloo/hubloo/internal/search/searchtest"
	"github.com/hubloo/hubloo/internal/search/sqlite"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	searchtest.Run(t, func(t *testing.T) searchtest.Stores {
		db := sqlitetest.Open(t)
		return searchtest.Stores{
			Users: usersqlite.New(db), Sessions: sessionsqlite.New(db), Items: itemsqlite.New(db, zerolog.Nop()),
			Projects: projectsqlite.New(db), Index: sqlite.New(db),
			Crowd: func(t *testing.T, userID, sessionID, text string) {
				t.Helper()
				_, err := db.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
					INSERT INTO items (id, session_id, user_id, position, content, text, created_at, updated_at)
					SELECT ? || '_' || i, ?, ?, 1000000 + i, x'', ?, 0, 0 FROM n`,
					sqlite.RecentItems+100, sessionID, sessionID, userID, text)
				require.NoError(t, err)
			},
		}
	})
}

// Only the most recent items holding the words are ranked: the best of them comes first, and an
// older one, however relevant, never comes back.
func TestTheBestOfTheMostRecentItemsAreRanked(t *testing.T) {
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	s := &hubloov1.Session{Kind: "claude_code", Title: "Session"}
	require.NoError(t, sessionsqlite.New(db).Create(t.Context(), owner.ID, s))
	_, err = db.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO items (id, session_id, user_id, position, content, text, created_at, updated_at)
		SELECT 'itm_' || i, ?, ?, i, x'', CASE
			WHEN i = 1 THEN 'needle needle needle'
			WHEN i = 200 THEN 'needle needle among few words'
			ELSE 'a needle lost among many other words of a long text, ' || i END, i, i
		FROM n`, sqlite.RecentItems+100, s.GetId(), owner.ID)
	require.NoError(t, err)

	hits, err := sqlite.New(db).Search(t.Context(), owner.ID, "needle", search.MaxLimit)

	require.NoError(t, err)
	require.NotEmpty(t, hits)
	assert.Equal(t, "itm_200", hits[0].GetItem().GetItemId(), "the best of the most recent")
	for _, hit := range hits {
		assert.NotEqual(t, "itm_1", hit.GetItem().GetItemId(), "older than the most recent")
	}
}

func TestFailuresOfTheDatabaseAreReturned(t *testing.T) {
	db := sqlitetest.Open(t)
	index := sqlite.New(db)
	require.NoError(t, db.Close())

	_, err := index.Search(t.Context(), "usr_1", "word", 0)

	require.ErrorContains(t, err, "search")
}

func TestModuleProvidesTheIndex(t *testing.T) {
	var index search.SearchIndex
	fxtest.New(t, fx.Supply(sqlitetest.Open(t)), sqlite.Module, fx.Populate(&index)).RequireStart().RequireStop()

	assert.NotNil(t, index)
}
