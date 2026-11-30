package sqlite_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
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
			Users: usersqlite.New(db), Sessions: sessionsqlite.New(db), Items: itemsqlite.New(db),
			Projects: projectsqlite.New(db), Index: sqlite.New(db),
		}
	})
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
