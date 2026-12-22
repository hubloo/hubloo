package sqlite_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	"github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/store"
)

func TestTheRepositoryOutsideAUnitOfWorkRefusesItsContext(t *testing.T) {
	_, repo, owner := setUp(t)
	ctx := store.ContextInTx(t.Context())

	require.ErrorIs(t, repo.Create(ctx, owner, sessiontest.Full()), store.ErrNested)
	_, err := repo.Get(ctx, owner, "ses_1")
	require.ErrorIs(t, err, store.ErrNested)
	_, err = repo.GetByExecutorSessionID(ctx, owner, "x")
	require.ErrorIs(t, err, store.ErrNested)
	_, err = repo.List(ctx, owner, true)
	require.ErrorIs(t, err, store.ErrNested)
	require.ErrorIs(t, repo.Update(ctx, owner, sessiontest.Full()), store.ErrNested)
	require.ErrorIs(t, repo.SetExecutorSessionID(ctx, owner, "ses_1", "x"), store.ErrNested)
	_, _, err = repo.ExecutorSessionID(ctx, owner, "ses_1")
	require.ErrorIs(t, err, store.ErrNested)
	_, _, err = repo.ListPage(ctx, owner, session.Page{})
	require.ErrorIs(t, err, store.ErrNested)
	_, err = repo.ConversationHeldByOthers(ctx, owner, "x")
	require.ErrorIs(t, err, store.ErrNested)
	_, err = repo.OfTasks(ctx, owner, []string{"tsk_1"})
	require.ErrorIs(t, err, store.ErrNested)
}

func TestTheReadCursorsOutsideAUnitOfWorkRefuseTheirContext(t *testing.T) {
	db, _, owner := setUp(t)
	ctx := store.ContextInTx(t.Context())

	require.ErrorIs(t, sqlite.NewReadCursors(db).Read(ctx, owner, "ses_1", 1), store.ErrNested)
}

func TestTheReadCursorsOfATransactionWorkInItsUnitOfWork(t *testing.T) {
	db, repo, owner := setUp(t)
	s := sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, s))
	tx, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	t.Cleanup(func() { _ = tx.Rollback() })

	require.NoError(t, sqlite.NewReadCursorsTx(tx).Wrote(store.ContextInTx(t.Context()), owner, s.GetId(), 1))
	require.NoError(t, tx.Commit())
	got, err := repo.Get(t.Context(), owner, s.GetId())

	require.NoError(t, err)
	assert.True(t, got.GetUnread())
}

func TestTheRepositoryOfATransactionWorksInItsUnitOfWork(t *testing.T) {
	db, _, owner := setUp(t)
	tx, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	t.Cleanup(func() { _ = tx.Rollback() })
	repo := sqlite.NewTx(tx)
	ctx := store.ContextInTx(t.Context())
	s := sessiontest.Full()

	require.NoError(t, repo.Create(ctx, owner, s))
	got, err := repo.Get(ctx, owner, s.GetId())

	require.NoError(t, err)
	sessiontest.Equal(t, s, got)
}
