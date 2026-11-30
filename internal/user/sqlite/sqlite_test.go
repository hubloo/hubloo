package sqlite_test

import (
	"testing"

	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/internal/user/usertest"
)

func TestContract(t *testing.T) {
	usertest.Run(t, func(t *testing.T) user.UserRepository { return sqlite.New(sqlitetest.Open(t)) })
}

func TestFailuresOfTheDatabaseAreReturned(t *testing.T) {
	db := sqlitetest.Open(t)
	repo := sqlite.New(db)
	require.NoError(t, db.Close())

	_, err := repo.EnsureDefault(t.Context())
	require.Error(t, err)
	_, err = repo.Create(t.Context(), "a")
	require.Error(t, err)
	_, err = repo.Get(t.Context(), "usr_1")
	require.Error(t, err)
}

func TestEnsureDefaultFailsWithoutItsTable(t *testing.T) {
	db := sqlitetest.Open(t)
	_, err := db.ExecContext(t.Context(), "DROP TABLE users")
	require.NoError(t, err)

	_, err = sqlite.New(db).EnsureDefault(t.Context())

	require.Error(t, err)
}

func TestModuleProvidesTheRepository(t *testing.T) {
	var repo user.UserRepository
	fxtest.New(t, fx.Supply(sqlitetest.Open(t)),
		sqlite.Module, fx.Populate(&repo)).RequireStart().RequireStop()

	_, err := repo.EnsureDefault(t.Context())

	require.NoError(t, err)
}
