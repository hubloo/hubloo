package sqlite_test

import (
	"context"
	"testing"

	"github.com/rs/zerolog"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	eventsqlite "github.com/hubloo/hubloo/internal/event/sqlite"
	historysqlite "github.com/hubloo/hubloo/internal/history/sqlite"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/store/sqlite"
	"github.com/hubloo/hubloo/internal/store/storetest"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	storetest.Run(t, func(t *testing.T) storetest.Repositories {
		db := sqlitetest.Open(t)
		return storetest.Repositories{
			Users: usersqlite.New(db), Sessions: sessionsqlite.New(db), Items: itemsqlite.New(db, zerolog.Nop()),
			Events: eventsqlite.New(db), Imports: historysqlite.New(db), Store: sqlite.New(db),
		}
	})
}

func TestWithTxFailsOnAClosedDatabase(t *testing.T) {
	db := sqlitetest.Open(t)
	require.NoError(t, db.Close())

	err := sqlite.New(db).WithTx(t.Context(), func(context.Context, store.Tx) error { return nil })

	require.ErrorContains(t, err, "begin a unit of work")
}

func TestModuleProvidesTheStore(t *testing.T) {
	var s store.Store
	fxtest.New(t, fx.Supply(sqlitetest.Open(t)), sqlite.Module, fx.Populate(&s)).RequireStart().RequireStop()

	assert.NotNil(t, s)
}
