package sqlite_test

import (
	"testing"

	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/history/historytest"
	"github.com/hubloo/hubloo/internal/history/sqlite"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	historytest.ImportRepositoryContract(t, func(t *testing.T) historytest.ImportRepositories {
		db := sqlitetest.Open(t)
		return historytest.ImportRepositories{
			Users: usersqlite.New(db), Sessions: sessionsqlite.New(db), Imports: sqlite.New(db),
		}
	})
}

func TestACorruptImportIsAnError(t *testing.T) {
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	sessions := sessionsqlite.New(db)
	imports := sqlite.New(db)
	for _, column := range []string{"cursor", "open"} {
		s := historytest.ImportedSession()
		require.NoError(t, sessions.Create(t.Context(), owner.ID, s))
		require.NoError(t, imports.Put(t.Context(), owner.ID, history.ImportState{SessionID: s.GetId()}))
		_, err = db.ExecContext(t.Context(), "UPDATE history_imports SET "+column+" = 'nope' WHERE session_id = ?", s.GetId())
		require.NoError(t, err)

		_, err = imports.Get(t.Context(), owner.ID, s.GetId())

		require.ErrorContains(t, err, "decode")
	}
}

func TestAClosedDatabaseIsAnError(t *testing.T) {
	db := sqlitetest.Open(t)
	imports := sqlite.New(db)
	require.NoError(t, db.Close())

	_, err := imports.Get(t.Context(), "usr_1", "ses_1")
	require.ErrorContains(t, err, "read the import")
	require.ErrorContains(t, imports.Put(t.Context(), "usr_1", history.ImportState{SessionID: "ses_1"}), "store the import")
	require.ErrorContains(t, imports.Delete(t.Context(), "usr_1", "ses_1"), "forget the import")
}

func TestModuleProvidesTheRepository(t *testing.T) {
	var imports history.ImportRepository
	app := fxtest.New(t, fx.Supply(sqlitetest.Open(t)), sqlite.Module, fx.Populate(&imports))
	app.RequireStart().RequireStop()

	require.NotNil(t, imports)
}
