package sqlite_test

import (
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/item/itemtest"
	"github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/store"
)

func TestTheRepositoryOutsideAUnitOfWorkRefusesItsContext(t *testing.T) {
	_, repo, owner, sessionID := setUp(t)
	ctx := store.ContextInTx(t.Context())

	require.ErrorIs(t, repo.Upsert(ctx, owner, itemtest.Text(sessionID, "x")), store.ErrNested)
	_, err := repo.Get(ctx, owner, "itm_1")
	require.ErrorIs(t, err, store.ErrNested)
	_, _, err = repo.ListPage(ctx, owner, sessionID, 0, 10)
	require.ErrorIs(t, err, store.ErrNested)
	_, _, err = repo.ListAgentPage(ctx, owner, sessionID, "", 0, 10)
	require.ErrorIs(t, err, store.ErrNested)
}

func TestTheRepositoryOfATransactionWorksInItsUnitOfWork(t *testing.T) {
	db, _, owner, sessionID := setUp(t)
	tx, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	t.Cleanup(func() { _ = tx.Rollback() })
	repo := sqlite.NewTx(tx)
	ctx := store.ContextInTx(t.Context())
	it := itemtest.Text(sessionID, "x")

	require.NoError(t, repo.Upsert(ctx, owner, it))
	got, err := repo.Get(ctx, owner, it.GetId())

	require.NoError(t, err)
	itemtest.Equal(t, it, got)
}
