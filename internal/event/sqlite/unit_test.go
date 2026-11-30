package sqlite_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/event/eventtest"
	"github.com/hubloo/hubloo/internal/event/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestTheLogOutsideAUnitOfWorkRefusesItsContext(t *testing.T) {
	log := sqlite.New(sqlitetest.Open(t))
	ctx := store.ContextInTx(t.Context())

	_, err := log.Append(ctx, "usr_1", eventtest.SessionChanged("ses_1"))
	require.ErrorIs(t, err, store.ErrNested)
	_, err = log.After(ctx, "usr_1", 0, 10)
	require.ErrorIs(t, err, store.ErrNested)
	_, err = log.Cursor(ctx, "usr_1")
	require.ErrorIs(t, err, store.ErrNested)
}

func TestTheLogOfATransactionWorksInItsUnitOfWork(t *testing.T) {
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	tx, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	t.Cleanup(func() { _ = tx.Rollback() })
	log := sqlite.NewTx(tx)
	ctx := store.ContextInTx(t.Context())

	seq, err := log.Append(ctx, owner.ID, eventtest.SessionChanged("ses_1"))
	require.NoError(t, err)
	cursor, err := log.Cursor(ctx, owner.ID)
	require.NoError(t, err)

	assert.Equal(t, seq, cursor)
}
