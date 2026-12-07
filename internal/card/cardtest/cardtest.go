// Package cardtest is the contract every card Repository passes.
package cardtest

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/user"
)

// Repositories are the repositories the contract runs against, sharing one store.
type Repositories struct {
	Users user.UserRepository
	Cards card.Repository
}

const session = "ses_1"

func record(cardID, key string, state hubloov1.CardState) card.Record {
	return card.Record{SessionID: session, CardID: cardID, Key: key, ItemID: "itm_" + cardID, State: state}
}

func asset(id string, size int64) card.Asset {
	return card.Asset{ID: id, MediaType: "image/png", Name: id + ".png", SHA256: "aa", Size: size, Width: 640, Height: 480}
}

// Run runs the contract against the repositories open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("PutThenGet", func(t *testing.T) {
		repos, owner := setUp(t, open)
		r := record("crd_1", "plan", hubloov1.CardState_CARD_STATE_SHOWN)

		require.NoError(t, repos.Cards.Put(t.Context(), owner, r))
		got, err := repos.Cards.Get(t.Context(), owner, session, "crd_1")

		require.NoError(t, err)
		assert.Equal(t, r, got)
		_, err = repos.Cards.Get(t.Context(), owner, session, "crd_2")
		require.ErrorIs(t, err, card.ErrCardNotFound)
		_, err = repos.Cards.Get(t.Context(), owner, "ses_2", "crd_1")
		require.ErrorIs(t, err, card.ErrCardNotFound)
	})

	t.Run("PutReplacesTheSameCard", func(t *testing.T) {
		repos, owner := setUp(t, open)
		require.NoError(t, repos.Cards.Put(t.Context(), owner, record("crd_1", "", hubloov1.CardState_CARD_STATE_WAITING)))

		require.NoError(t, repos.Cards.Put(t.Context(), owner, record("crd_1", "", hubloov1.CardState_CARD_STATE_ANSWERED)))

		got, err := repos.Cards.Get(t.Context(), owner, session, "crd_1")
		require.NoError(t, err)
		assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, got.State)
		waiting, err := repos.Cards.Waiting(t.Context(), owner, session)
		require.NoError(t, err)
		assert.Empty(t, waiting)
	})

	t.Run("ByKeyFindsTheKeyedCard", func(t *testing.T) {
		repos, owner := setUp(t, open)
		require.NoError(t, repos.Cards.Put(t.Context(), owner, record("crd_1", "plan", hubloov1.CardState_CARD_STATE_SHOWN)))
		require.NoError(t, repos.Cards.Put(t.Context(), owner, record("crd_2", "", hubloov1.CardState_CARD_STATE_SHOWN)))
		require.NoError(t, repos.Cards.Put(t.Context(), owner, record("crd_3", "", hubloov1.CardState_CARD_STATE_SHOWN)))

		got, err := repos.Cards.ByKey(t.Context(), owner, session, "plan")

		require.NoError(t, err)
		assert.Equal(t, "crd_1", got.CardID)
		_, err = repos.Cards.ByKey(t.Context(), owner, session, "other")
		require.ErrorIs(t, err, card.ErrCardNotFound)
		_, err = repos.Cards.ByKey(t.Context(), owner, session, "")
		require.ErrorIs(t, err, card.ErrCardNotFound, "cards without a key have no key to find them by")
	})

	t.Run("AnotherUserFindsNothing", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		require.NoError(t, repos.Cards.Put(t.Context(), owner, record("crd_1", "plan", hubloov1.CardState_CARD_STATE_WAITING)))
		require.NoError(t, repos.Cards.PutAsset(t.Context(), owner, session, asset("ast_1", 3), []byte("png")))

		_, err = repos.Cards.Get(t.Context(), other.ID, session, "crd_1")
		require.ErrorIs(t, err, card.ErrCardNotFound)
		_, err = repos.Cards.ByKey(t.Context(), other.ID, session, "plan")
		require.ErrorIs(t, err, card.ErrCardNotFound)
		_, _, err = repos.Cards.Asset(t.Context(), other.ID, session, "ast_1")
		require.ErrorIs(t, err, card.ErrCardNotFound)
		waiting, err := repos.Cards.Waiting(t.Context(), other.ID, session)
		require.NoError(t, err)
		assert.Empty(t, waiting)
		size, err := repos.Cards.AssetBytes(t.Context(), other.ID, session)
		require.NoError(t, err)
		assert.Zero(t, size)
	})

	t.Run("WaitingListsOnlyWaitingCards", func(t *testing.T) {
		repos, owner := setUp(t, open)
		require.NoError(t, repos.Cards.Put(t.Context(), owner, record("crd_1", "", hubloov1.CardState_CARD_STATE_WAITING)))
		require.NoError(t, repos.Cards.Put(t.Context(), owner, record("crd_2", "", hubloov1.CardState_CARD_STATE_SHOWN)))
		require.NoError(t, repos.Cards.Put(t.Context(), owner, record("crd_3", "", hubloov1.CardState_CARD_STATE_ANSWERED)))
		require.NoError(t, repos.Cards.Put(t.Context(), owner, record("crd_4", "", hubloov1.CardState_CARD_STATE_WAITING)))
		elsewhere := record("crd_5", "", hubloov1.CardState_CARD_STATE_WAITING)
		elsewhere.SessionID = "ses_2"
		require.NoError(t, repos.Cards.Put(t.Context(), owner, elsewhere))

		got, err := repos.Cards.Waiting(t.Context(), owner, session)

		require.NoError(t, err)
		require.Len(t, got, 2)
		assert.Equal(t, "crd_1", got[0].CardID)
		assert.Equal(t, "crd_4", got[1].CardID)
	})

	t.Run("PutAssetStoresOneBlobForTwoUses", func(t *testing.T) {
		repos, owner := setUp(t, open)
		data := []byte("png-bytes")

		require.NoError(t, repos.Cards.PutAsset(t.Context(), owner, session, asset("ast_1", int64(len(data))), data))
		require.NoError(t, repos.Cards.PutAsset(t.Context(), owner, session, asset("ast_2", int64(len(data))), data))

		size, err := repos.Cards.AssetBytes(t.Context(), owner, session)
		require.NoError(t, err)
		assert.Equal(t, int64(2*len(data)), size)
		got, bytes, err := repos.Cards.Asset(t.Context(), owner, session, "ast_2")
		require.NoError(t, err)
		assert.Equal(t, asset("ast_2", int64(len(data))), got)
		assert.Equal(t, data, bytes)
		_, _, err = repos.Cards.Asset(t.Context(), owner, session, "ast_3")
		require.ErrorIs(t, err, card.ErrCardNotFound)
	})

	t.Run("DeleteAssetsRemovesTheAssetsNamedAndTheBytesNoneHolds", func(t *testing.T) {
		repos, owner := setUp(t, open)
		kept, gone := asset("ast_1", 4), asset("ast_2", 4)
		gone.SHA256 = "bb"
		require.NoError(t, repos.Cards.PutAsset(t.Context(), owner, session, kept, []byte("kept")))
		require.NoError(t, repos.Cards.PutAsset(t.Context(), owner, session, gone, []byte("gone")))

		require.NoError(t, repos.Cards.DeleteAssets(t.Context(), owner, session, []string{"ast_2", "ast_9"}))

		_, _, err := repos.Cards.Asset(t.Context(), owner, session, "ast_2")
		require.ErrorIs(t, err, card.ErrCardNotFound)
		_, data, err := repos.Cards.Asset(t.Context(), owner, session, "ast_1")
		require.NoError(t, err, "an asset not named stays")
		assert.Equal(t, []byte("kept"), data)
		size, err := repos.Cards.AssetBytes(t.Context(), owner, session)
		require.NoError(t, err)
		assert.Equal(t, int64(4), size)

		// The bytes of a sum are kept once, the first time: bytes kept again under the sum of the
		// asset deleted are read back only if its own went with it.
		gone.ID = "ast_3"
		require.NoError(t, repos.Cards.PutAsset(t.Context(), owner, session, gone, []byte("anew")))
		_, data, err = repos.Cards.Asset(t.Context(), owner, session, "ast_3")
		require.NoError(t, err)
		assert.Equal(t, []byte("anew"), data, "the bytes no asset holds go with the last one")
	})

	t.Run("DeleteAssetsKeepsTheBytesAnotherAssetHolds", func(t *testing.T) {
		repos, owner := setUp(t, open)
		data := []byte("png")
		require.NoError(t, repos.Cards.PutAsset(t.Context(), owner, session, asset("ast_1", 3), data))
		require.NoError(t, repos.Cards.PutAsset(t.Context(), owner, session, asset("ast_2", 3), data))
		require.NoError(t, repos.Cards.PutAsset(t.Context(), owner, "ses_2", asset("ast_3", 3), data))
		require.NoError(t, repos.Cards.Copy(t.Context(), owner, session, "ses_fork", nil))

		require.NoError(t, repos.Cards.DeleteAssets(t.Context(), owner, session, []string{"ast_1", "ast_2"}))

		for sessionID, assetID := range map[string]string{"ses_2": "ast_3", "ses_fork": "ast_1"} {
			_, got, err := repos.Cards.Asset(t.Context(), owner, sessionID, assetID)
			require.NoError(t, err, sessionID)
			assert.Equal(t, data, got, sessionID)
		}
		size, err := repos.Cards.AssetBytes(t.Context(), owner, session)
		require.NoError(t, err)
		assert.Zero(t, size)
	})

	t.Run("DeleteAssetsOfAnotherUserOrSessionRemovesNothing", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		require.NoError(t, repos.Cards.PutAsset(t.Context(), owner, session, asset("ast_1", 3), []byte("png")))

		require.NoError(t, repos.Cards.DeleteAssets(t.Context(), other.ID, session, []string{"ast_1"}))
		require.NoError(t, repos.Cards.DeleteAssets(t.Context(), owner, "ses_2", []string{"ast_1"}))
		require.NoError(t, repos.Cards.DeleteAssets(t.Context(), owner, session, nil))

		_, data, err := repos.Cards.Asset(t.Context(), owner, session, "ast_1")
		require.NoError(t, err)
		assert.Equal(t, []byte("png"), data)
	})

	t.Run("CopyKeepsIdsAndAssets", func(t *testing.T) {
		repos, owner := setUp(t, open)
		require.NoError(t, repos.Cards.Put(t.Context(), owner, record("crd_1", "plan", hubloov1.CardState_CARD_STATE_ANSWERED)))
		require.NoError(t, repos.Cards.Put(t.Context(), owner, record("crd_2", "", hubloov1.CardState_CARD_STATE_SHOWN)))
		require.NoError(t, repos.Cards.PutAsset(t.Context(), owner, session, asset("ast_1", 3), []byte("png")))

		require.NoError(t, repos.Cards.Copy(t.Context(), owner, session, "ses_2", map[string]string{"itm_crd_1": "itm_fork"}))

		got, err := repos.Cards.Get(t.Context(), owner, "ses_2", "crd_1")
		require.NoError(t, err)
		want := record("crd_1", "plan", hubloov1.CardState_CARD_STATE_ANSWERED)
		want.SessionID, want.ItemID = "ses_2", "itm_fork"
		assert.Equal(t, want, got)
		byKey, err := repos.Cards.ByKey(t.Context(), owner, "ses_2", "plan")
		require.NoError(t, err)
		assert.Equal(t, want, byKey)
		_, err = repos.Cards.Get(t.Context(), owner, "ses_2", "crd_2")
		require.ErrorIs(t, err, card.ErrCardNotFound, "a card whose item is not in the map is not copied")
		a, data, err := repos.Cards.Asset(t.Context(), owner, "ses_2", "ast_1")
		require.NoError(t, err)
		assert.Equal(t, asset("ast_1", 3), a)
		assert.Equal(t, []byte("png"), data)
		_, err = repos.Cards.Get(t.Context(), owner, session, "crd_1")
		require.NoError(t, err, "the source keeps its cards")
		source, err := repos.Cards.Get(t.Context(), owner, session, "crd_1")
		require.NoError(t, err)
		assert.Equal(t, "itm_crd_1", source.ItemID, "the source keeps its item")
	})
}

func setUp(t *testing.T, open func(t *testing.T) Repositories) (Repositories, string) {
	t.Helper()
	repos := open(t)
	owner, err := repos.Users.EnsureDefault(t.Context())
	require.NoError(t, err)
	return repos, owner.ID
}
