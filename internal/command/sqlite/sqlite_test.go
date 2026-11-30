package sqlite_test

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/command"
	"github.com/hubloo/hubloo/internal/command/commandtest"
	"github.com/hubloo/hubloo/internal/command/sqlite"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/store"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	commandtest.Run(t, func(t *testing.T) commandtest.Repositories {
		db := sqlitetest.Open(t)
		return commandtest.Repositories{Users: usersqlite.New(db), Commands: sqlite.New(db)}
	})
}

func TestTheLogOutsideAUnitOfWorkRefusesItsContext(t *testing.T) {
	commands := sqlite.New(sqlitetest.Open(t))
	ctx := store.ContextInTx(t.Context())

	_, _, err := commands.Record(ctx, "usr_1", "ses_1", "cmd_1", "")
	require.ErrorIs(t, err, store.ErrNested)
	require.ErrorIs(t, commands.Forget(ctx, "usr_1", "ses_1", "cmd_1"), store.ErrNested)
	_, err = commands.Prune(ctx, "usr_1", time.Now())
	require.ErrorIs(t, err, store.ErrNested)
}

func TestTheLogOfATransactionWorksInItsUnitOfWork(t *testing.T) {
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	tx, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	t.Cleanup(func() { _ = tx.Rollback() })
	ctx := store.ContextInTx(t.Context())

	fresh, _, err := sqlite.NewTx(tx).Record(ctx, owner.ID, "ses_1", "cmd_1", "")
	require.NoError(t, err)
	require.NoError(t, sqlite.NewTx(tx).Forget(ctx, owner.ID, "ses_1", "cmd_1"))

	assert.True(t, fresh)
}

func TestFailuresOfTheDatabaseAreReturned(t *testing.T) {
	db := sqlitetest.Open(t)
	commands := sqlite.New(db)
	require.NoError(t, db.Close())

	_, _, err := commands.Record(t.Context(), "usr_1", "ses_1", "cmd_1", "")
	require.Error(t, err)
	require.ErrorContains(t, commands.Forget(t.Context(), "usr_1", "ses_1", "cmd_1"), "forget the command")
	_, err = commands.Prune(t.Context(), "usr_1", time.Now())
	require.ErrorContains(t, err, "prune the commands")
}

func TestARecordedCommandThatCannotBeReadIsAnError(t *testing.T) {
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	commands := sqlite.New(db)
	_, _, err = commands.Record(t.Context(), owner.ID, "ses_1", "cmd_1", "")
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "ALTER TABLE commands RENAME COLUMN result TO gone")
	require.NoError(t, err)

	_, _, err = commands.Record(t.Context(), owner.ID, "ses_1", "cmd_1", "")

	require.ErrorContains(t, err, "record the command")
}

func TestModuleProvidesTheLog(t *testing.T) {
	var commands command.CommandLog
	fxtest.New(t, fx.Supply(sqlitetest.Open(t)), sqlite.Module, fx.Populate(&commands)).RequireStart().RequireStop()

	assert.NotNil(t, commands)
}
