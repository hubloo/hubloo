package sqlite_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/cardtest"
	"github.com/hubloo/hubloo/internal/card/sqlite"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/store"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	cardtest.Run(t, func(t *testing.T) cardtest.Repositories {
		db := sqlitetest.Open(t)
		return cardtest.Repositories{Users: usersqlite.New(db), Cards: sqlite.New(db)}
	})
}

func TestTheRepositoryRefusesTheContextOfAUnitOfWork(t *testing.T) {
	cards := sqlite.New(sqlitetest.Open(t))
	ctx := store.ContextInTx(t.Context())

	require.ErrorIs(t, cards.Put(ctx, "usr_1", card.Record{CardID: "crd_1"}), store.ErrNested)
	_, err := cards.Get(ctx, "usr_1", "ses_1", "crd_1")
	require.ErrorIs(t, err, store.ErrNested)
	_, err = cards.ByKey(ctx, "usr_1", "ses_1", "plan")
	require.ErrorIs(t, err, store.ErrNested)
	_, err = cards.Waiting(ctx, "usr_1", "ses_1")
	require.ErrorIs(t, err, store.ErrNested)
	require.ErrorIs(t, cards.Copy(ctx, "usr_1", "ses_1", "ses_2", nil), store.ErrNested)
	require.ErrorIs(t, cards.PutAsset(ctx, "usr_1", "ses_1", card.Asset{ID: "ast_1"}, nil), store.ErrNested)
	_, _, err = cards.Asset(ctx, "usr_1", "ses_1", "ast_1")
	require.ErrorIs(t, err, store.ErrNested)
	require.ErrorIs(t, cards.DeleteAssets(ctx, "usr_1", "ses_1", []string{"ast_1"}), store.ErrNested)
	_, err = cards.AssetBytes(ctx, "usr_1", "ses_1")
	require.ErrorIs(t, err, store.ErrNested)
}

func TestFailuresOfTheDatabaseAreReturned(t *testing.T) {
	db := sqlitetest.Open(t)
	cards := sqlite.New(db)
	require.NoError(t, db.Close())

	require.ErrorContains(t, cards.Put(t.Context(), "usr_1", card.Record{CardID: "crd_1"}), "keep the card")
	_, err := cards.Get(t.Context(), "usr_1", "ses_1", "crd_1")
	require.ErrorContains(t, err, "read the card")
	_, err = cards.ByKey(t.Context(), "usr_1", "ses_1", "plan")
	require.ErrorContains(t, err, "read the card")
	_, err = cards.Waiting(t.Context(), "usr_1", "ses_1")
	require.ErrorContains(t, err, "list the waiting cards")
	require.ErrorContains(t, cards.Copy(t.Context(), "usr_1", "ses_1", "ses_2", map[string]string{"itm_crd_1": "itm_new"}), "copy the cards")
	require.ErrorContains(t, cards.PutAsset(t.Context(), "usr_1", "ses_1", card.Asset{ID: "ast_1"}, nil), "keep the asset")
	_, _, err = cards.Asset(t.Context(), "usr_1", "ses_1", "ast_1")
	require.ErrorContains(t, err, "read the asset")
	require.ErrorContains(t, cards.DeleteAssets(t.Context(), "usr_1", "ses_1", []string{"ast_1"}), "delete the assets")
	_, err = cards.AssetBytes(t.Context(), "usr_1", "ses_1")
	require.ErrorContains(t, err, "count the bytes of the assets")
}

func TestModuleProvidesTheRepository(t *testing.T) {
	var cards card.Repository
	fxtest.New(t, fx.Supply(sqlitetest.Open(t)), sqlite.Module, fx.Populate(&cards)).RequireStart().RequireStop()

	assert.NotNil(t, cards)
}
