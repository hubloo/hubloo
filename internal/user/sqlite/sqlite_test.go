package sqlite_test

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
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
	_, err = repo.FindByName(t.Context(), "a")
	require.Error(t, err)
	_, err = repo.List(t.Context())
	require.Error(t, err)
	require.Error(t, repo.Remove(t.Context(), "usr_1"))
}

func TestRemoveFailsWhenTheUsersCannotBeRead(t *testing.T) {
	db := sqlitetest.Open(t)
	_, err := db.ExecContext(t.Context(), "DROP TABLE users")
	require.NoError(t, err)

	require.ErrorContains(t, sqlite.New(db).Remove(t.Context(), "usr_1"), "find the default user")
}

func TestRemoveFailsWhenTheUserCannotBeMarked(t *testing.T) {
	db := sqlitetest.Open(t)
	repo := sqlite.New(db)
	_, err := repo.EnsureDefault(t.Context())
	require.NoError(t, err)
	other, err := repo.Create(t.Context(), "other")
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "CREATE TRIGGER keep BEFORE UPDATE ON users BEGIN SELECT RAISE(ABORT, 'kept'); END")
	require.NoError(t, err)

	require.ErrorContains(t, repo.Remove(t.Context(), other.ID), "remove a user")
}

func TestListFailsOnACorruptUser(t *testing.T) {
	db := sqlitetest.Open(t)
	_, err := db.ExecContext(t.Context(), "CREATE TABLE broken (id TEXT); DROP TABLE users; "+
		"CREATE TABLE users (id TEXT, name TEXT, created_at TEXT, deleted INTEGER DEFAULT 0); "+
		"INSERT INTO users (id, name, created_at) VALUES ('usr_1', 'a', 'soon')")
	require.NoError(t, err)

	_, err = sqlite.New(db).List(t.Context())

	require.ErrorContains(t, err, "read a user")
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

func TestRemoveFailsWhenTheConversationsCannotMove(t *testing.T) {
	db := sqlitetest.Open(t)
	repo := sqlite.New(db)
	_, err := repo.EnsureDefault(t.Context())
	require.NoError(t, err)
	person, err := repo.Create(t.Context(), "antoine")
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "DROP TABLE deleted_conversations")
	require.NoError(t, err)

	require.ErrorContains(t, repo.Remove(t.Context(), person.ID), "give the conversations")
	got, err := repo.Get(t.Context(), person.ID)
	require.NoError(t, err)
	assert.Equal(t, person, got, "still there")
}

func TestRemoveFailsWhenTheKeysCannotBeDeleted(t *testing.T) {
	db := sqlitetest.Open(t)
	repo := sqlite.New(db)
	_, err := repo.EnsureDefault(t.Context())
	require.NoError(t, err)
	person, err := repo.Create(t.Context(), "antoine")
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "DROP TABLE user_keys")
	require.NoError(t, err)

	require.ErrorContains(t, repo.Remove(t.Context(), person.ID), "delete the keys of the user")
}

func TestEnsureDefaultFindsTheUserWhileAWriteHoldsTheDatabase(t *testing.T) {
	db := sqlitetest.Open(t)
	repo := sqlite.New(db)
	created, err := repo.EnsureDefault(t.Context())
	require.NoError(t, err)
	holder, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	t.Cleanup(func() { _ = holder.Rollback() })

	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	found, err := repo.EnsureDefault(ctx)

	require.NoError(t, err)
	assert.Equal(t, created.ID, found.ID)
}

func TestEnsureDefaultFailsWhenTheUsersCannotBeRead(t *testing.T) {
	db := sqlitetest.Open(t)
	_, err := db.ExecContext(t.Context(), "DROP TABLE users")
	require.NoError(t, err)

	_, err = sqlite.New(db).EnsureDefault(t.Context())

	require.ErrorContains(t, err, "read a user")
}

func TestTwoFirstCallersOfEnsureDefaultEndUpWithTheSameUser(t *testing.T) {
	db := sqlitetest.Open(t)
	holder, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	t.Cleanup(func() { _ = holder.Rollback() })
	_, err = holder.ExecContext(t.Context(),
		"INSERT INTO users (id, name, created_at) VALUES ('usr_first', 'first', 1)")
	require.NoError(t, err)
	type result struct {
		found *user.User
		err   error
	}
	done := make(chan result, 1)
	go func() {
		found, err := sqlite.New(db).EnsureDefault(t.Context())
		done <- result{found, err}
	}()
	// The insert stays unseen until it commits: EnsureDefault reads no user, then waits for the lock.
	time.Sleep(100 * time.Millisecond)
	require.NoError(t, holder.Commit())

	got := <-done
	require.NoError(t, got.err)
	assert.Equal(t, "usr_first", got.found.ID)
}
