package sqlite_test

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/menu"
	"github.com/hubloo/hubloo/internal/menu/menutest"
	"github.com/hubloo/hubloo/internal/menu/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	menutest.Run(t, func(t *testing.T) menutest.Repositories {
		db := sqlitetest.Open(t)
		return menutest.Repositories{Users: usersqlite.New(db), Menus: sqlite.New(db)}
	})
}

func TestTheRepositoryRefusesTheContextOfAUnitOfWork(t *testing.T) {
	menus := sqlite.New(sqlitetest.Open(t))
	ctx := store.ContextInTx(t.Context())

	_, err := menus.Get(ctx, "usr_1", "models")
	require.ErrorIs(t, err, store.ErrNested)
	require.ErrorIs(t, menus.Put(ctx, "usr_1", menu.Menu{Key: "models"}), store.ErrNested)
	_, err = menus.Prune(ctx, "usr_1", time.Now())
	require.ErrorIs(t, err, store.ErrNested)
}

func TestFailuresOfTheDatabaseAreReturned(t *testing.T) {
	db := sqlitetest.Open(t)
	menus := sqlite.New(db)
	require.NoError(t, db.Close())

	_, err := menus.Get(t.Context(), "usr_1", "models")
	require.ErrorContains(t, err, "read the menu")
	require.ErrorContains(t, menus.Put(t.Context(), "usr_1", menu.Menu{Key: "models"}), "keep the menu")
	_, err = menus.Prune(t.Context(), "usr_1", time.Now())
	require.ErrorContains(t, err, "prune the menus")
}

func TestModuleProvidesTheRepository(t *testing.T) {
	var menus menu.MenuRepository
	fxtest.New(t, fx.Supply(sqlitetest.Open(t)), sqlite.Module, fx.Populate(&menus)).RequireStart().RequireStop()

	assert.NotNil(t, menus)
}
