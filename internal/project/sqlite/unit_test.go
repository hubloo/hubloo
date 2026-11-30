package sqlite_test

import (
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/project/projecttest"
	"github.com/hubloo/hubloo/internal/project/sqlite"
	"github.com/hubloo/hubloo/internal/store"
)

func TestTheRepositoryRefusesTheContextOfAUnitOfWork(t *testing.T) {
	repo := sqlite.New(sqlitetest.Open(t))
	ctx := store.ContextInTx(t.Context())

	_, err := repo.Ensure(ctx, "usr_1", projecttest.Remote())
	require.ErrorIs(t, err, store.ErrNested)
	_, err = repo.Get(ctx, "usr_1", "prj_1")
	require.ErrorIs(t, err, store.ErrNested)
	_, err = repo.List(ctx, "usr_1")
	require.ErrorIs(t, err, store.ErrNested)
}
