// Package importertest is the contract every SettingsRepository passes.
package importertest

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/importer"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
)

// Repositories are the repositories the contract runs against, sharing one store.
type Repositories struct {
	Users    user.UserRepository
	Settings importer.SettingsRepository
}

// Run runs the contract against the repositories open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("answers the defaults to a user who never changed the settings", func(t *testing.T) {
		repos, owner := setUp(t, open)

		got, err := repos.Settings.Get(t.Context(), owner)

		require.NoError(t, err)
		assert.Equal(t, importer.DefaultSettings, got)
		assert.True(t, got.AutoImport)
		assert.False(t, got.ImportExisting)
	})

	t.Run("keeps the settings and replaces them", func(t *testing.T) {
		repos, owner := setUp(t, open)
		last := importer.Settings{
			ImportExisting:     true,
			ExistingImportedAt: time.Date(2026, 11, 30, 9, 0, 0, 1, time.UTC),
			FollowedAt:         time.Date(2026, 11, 30, 10, 0, 0, 2, time.UTC),
		}

		first := importer.Settings{AutoImport: true, ImportExisting: true}
		require.NoError(t, repos.Settings.Put(t.Context(), owner, first))
		kept, err := repos.Settings.Get(t.Context(), owner)
		require.NoError(t, err)
		assert.Equal(t, first, kept, "no time stays no time")
		require.NoError(t, repos.Settings.Put(t.Context(), owner, last))
		got, err := repos.Settings.Get(t.Context(), owner)

		require.NoError(t, err)
		assert.Equal(t, last, got)
	})

	t.Run("keeps the settings of the user apart", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		require.NoError(t, repos.Settings.Put(t.Context(), owner, importer.Settings{ImportExisting: true}))

		got, err := repos.Settings.Get(t.Context(), other.ID)

		require.NoError(t, err)
		assert.Equal(t, importer.DefaultSettings, got)
	})

	t.Run("refuses the settings of an unknown user", func(t *testing.T) {
		repos, _ := setUp(t, open)

		err := repos.Settings.Put(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz", importer.DefaultSettings)

		require.ErrorIs(t, err, user.ErrNotFound)
	})

	t.Run("refuses the ctx of a unit of work", func(t *testing.T) {
		repos, owner := setUp(t, open)
		ctx := store.ContextInTx(t.Context())

		_, err := repos.Settings.Get(ctx, owner)
		require.ErrorIs(t, err, store.ErrNested)
		require.ErrorIs(t, repos.Settings.Put(ctx, owner, importer.DefaultSettings), store.ErrNested)
	})
}

func setUp(t *testing.T, open func(t *testing.T) Repositories) (Repositories, string) {
	t.Helper()
	repos := open(t)
	owner, err := repos.Users.EnsureDefault(t.Context())
	require.NoError(t, err)
	return repos, owner.ID
}
