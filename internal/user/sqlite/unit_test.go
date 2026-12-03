package sqlite_test

import (
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestTheRepositoryRefusesTheContextOfAUnitOfWork(t *testing.T) {
	repo := sqlite.New(sqlitetest.Open(t))
	ctx := store.ContextInTx(t.Context())

	_, err := repo.EnsureDefault(ctx)
	require.ErrorIs(t, err, store.ErrNested)
	_, err = repo.Create(ctx, "a")
	require.ErrorIs(t, err, store.ErrNested)
	_, err = repo.Get(ctx, "usr_1")
	require.ErrorIs(t, err, store.ErrNested)
	_, err = repo.FindByName(ctx, "a")
	require.ErrorIs(t, err, store.ErrNested)
	_, err = repo.List(ctx)
	require.ErrorIs(t, err, store.ErrNested)
	require.ErrorIs(t, repo.Remove(ctx, "usr_1"), store.ErrNested)
}
