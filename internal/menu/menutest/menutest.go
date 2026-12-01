// Package menutest is the contract every MenuRepository passes.
package menutest

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/menu"
	"github.com/hubloo/hubloo/internal/user"
)

// Repositories are the repositories the contract runs against, sharing one store.
type Repositories struct {
	Users user.UserRepository
	Menus menu.MenuRepository
}

// at is a time of the menus, to the nanosecond, as they are kept.
var at = time.Date(2026, 11, 30, 12, 0, 0, 123456789, time.UTC)

// Run runs the contract against the repositories open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("keeps a menu under its key", func(t *testing.T) {
		repos, owner := setUp(t, open)
		_, err := repos.Menus.Get(t.Context(), owner, "models")
		require.ErrorIs(t, err, menu.ErrNotFound)

		require.NoError(t, repos.Menus.Put(t.Context(), owner, menu.Menu{Key: "models", Data: []byte("opus"), RefreshedAt: at}))
		got, err := repos.Menus.Get(t.Context(), owner, "models")

		require.NoError(t, err)
		assert.Equal(t, "models", got.Key)
		assert.Equal(t, []byte("opus"), got.Data)
		assert.True(t, at.Equal(got.RefreshedAt))
	})

	t.Run("replaces the menu kept under a key", func(t *testing.T) {
		repos, owner := setUp(t, open)
		require.NoError(t, repos.Menus.Put(t.Context(), owner, menu.Menu{Key: "commands", Data: []byte("old"), RefreshedAt: at}))
		later := at.Add(time.Minute)

		require.NoError(t, repos.Menus.Put(t.Context(), owner, menu.Menu{Key: "commands", Data: []byte("new"), RefreshedAt: later}))
		got, err := repos.Menus.Get(t.Context(), owner, "commands")

		require.NoError(t, err)
		assert.Equal(t, []byte("new"), got.Data)
		assert.True(t, later.Equal(got.RefreshedAt))
	})

	t.Run("prunes the menus of the user refreshed before a time", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		require.NoError(t, repos.Menus.Put(t.Context(), owner, menu.Menu{Key: "old", Data: []byte("a"), RefreshedAt: at}))
		require.NoError(t, repos.Menus.Put(t.Context(), owner, menu.Menu{Key: "recent", Data: []byte("b"), RefreshedAt: at.Add(time.Hour)}))
		require.NoError(t, repos.Menus.Put(t.Context(), other.ID, menu.Menu{Key: "old", Data: []byte("c"), RefreshedAt: at}))

		pruned, err := repos.Menus.Prune(t.Context(), owner, at.Add(time.Minute))
		require.NoError(t, err)

		assert.Equal(t, int64(1), pruned)
		_, err = repos.Menus.Get(t.Context(), owner, "old")
		require.ErrorIs(t, err, menu.ErrNotFound)
		_, err = repos.Menus.Get(t.Context(), owner, "recent")
		require.NoError(t, err)
		_, err = repos.Menus.Get(t.Context(), other.ID, "old")
		require.NoError(t, err, "the menus of another user stay")
	})

	t.Run("refuses a menu of an unknown user", func(t *testing.T) {
		repos, _ := setUp(t, open)

		err := repos.Menus.Put(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz", menu.Menu{Key: "models", RefreshedAt: at})

		require.ErrorIs(t, err, user.ErrNotFound)
	})

	t.Run("never mixes the menus of two users", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		require.NoError(t, repos.Menus.Put(t.Context(), owner, menu.Menu{Key: "models", Data: []byte("mine"), RefreshedAt: at}))

		_, err = repos.Menus.Get(t.Context(), other.ID, "models")
		require.ErrorIs(t, err, menu.ErrNotFound)
		require.NoError(t, repos.Menus.Put(t.Context(), other.ID, menu.Menu{Key: "models", Data: []byte("theirs"), RefreshedAt: at}))
		mine, err := repos.Menus.Get(t.Context(), owner, "models")
		require.NoError(t, err)

		assert.Equal(t, []byte("mine"), mine.Data)
	})
}

func setUp(t *testing.T, open func(t *testing.T) Repositories) (Repositories, string) {
	t.Helper()
	repos := open(t)
	owner, err := repos.Users.EnsureDefault(t.Context())
	require.NoError(t, err)
	return repos, owner.ID
}
