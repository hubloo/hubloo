package sqlite_test

import (
	"testing"

	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/executor"
	"github.com/hubloo/hubloo/internal/inspector"
	"github.com/hubloo/hubloo/internal/inspector/inspectortest"
	"github.com/hubloo/hubloo/internal/inspector/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	inspectortest.Run(t, func(t *testing.T) inspectortest.Repositories {
		db := sqlitetest.Open(t)
		return inspectortest.Repositories{Users: usersqlite.New(db), Limits: sqlite.New(db)}
	})
}

func TestAClosedDatabaseIsAnError(t *testing.T) {
	db := sqlitetest.Open(t)
	limits := sqlite.New(db)
	require.NoError(t, db.Close())

	_, err := limits.Get(t.Context(), "usr_1", "")
	require.ErrorContains(t, err, "read the limits")
	require.ErrorContains(t, limits.Put(t.Context(), "usr_1", "", []executor.Limit{{Kind: "five_hour"}}), "store the limits")
}

func TestModuleProvidesTheRepository(t *testing.T) {
	var limits inspector.LimitRepository
	fxtest.New(t, fx.Supply(sqlitetest.Open(t)), sqlite.Module, fx.Populate(&limits)).RequireStart().RequireStop()

	require.NotNil(t, limits)
}
