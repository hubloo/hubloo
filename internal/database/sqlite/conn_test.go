package sqlite_test

import (
	"database/sql"
	"errors"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
)

func countUsers(t *testing.T, db *sql.DB) int {
	t.Helper()
	var count int
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT count(*) FROM users").Scan(&count))
	return count
}

func addUser(t *testing.T, conn sqlite.Conn, userID string) error {
	t.Helper()
	_, err := conn.ExecContext(t.Context(), "INSERT INTO users (id, name, created_at) VALUES (?, 'a', 0)", userID)
	return err
}

func TestInTxCommitsWhenTheWorkSucceeds(t *testing.T) {
	db := sqlitetest.Open(t)

	err := sqlite.InTx(t.Context(), db, func(conn sqlite.Conn) error {
		_, isTx := conn.(*sql.Tx)
		assert.True(t, isTx)
		return addUser(t, conn, "usr_1")
	})

	require.NoError(t, err)
	assert.Equal(t, 1, countUsers(t, db))
}

func TestInTxRollsBackWhenTheWorkFails(t *testing.T) {
	db := sqlitetest.Open(t)
	failure := errors.New("failure")

	err := sqlite.InTx(t.Context(), db, func(conn sqlite.Conn) error {
		require.NoError(t, addUser(t, conn, "usr_1"))
		return failure
	})

	require.ErrorIs(t, err, failure)
	assert.Zero(t, countUsers(t, db))
}

func TestInTxJoinsTheTransactionItIsGiven(t *testing.T) {
	db := sqlitetest.Open(t)
	tx, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)

	require.NoError(t, sqlite.InTx(t.Context(), tx, func(conn sqlite.Conn) error {
		assert.Same(t, tx, conn)
		return addUser(t, conn, "usr_1")
	}))
	require.NoError(t, tx.Rollback())

	assert.Zero(t, countUsers(t, db))
}

func TestInTxFailsOnAClosedDatabase(t *testing.T) {
	db := sqlitetest.Open(t)
	require.NoError(t, db.Close())

	err := sqlite.InTx(t.Context(), db, func(sqlite.Conn) error { return nil })

	require.ErrorContains(t, err, "begin")
}
