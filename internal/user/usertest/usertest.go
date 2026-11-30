// Package usertest is the contract every UserRepository passes.
package usertest

import (
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Run runs the contract against the repositories open returns, each one new and empty.
func Run(t *testing.T, open func(t *testing.T) user.UserRepository) {
	t.Helper()

	t.Run("lists the users, the first created first", func(t *testing.T) {
		repo := open(t)
		none, err := repo.List(t.Context())
		require.NoError(t, err)
		first, err := repo.EnsureDefault(t.Context())
		require.NoError(t, err)
		second, err := repo.Create(t.Context(), "second")
		require.NoError(t, err)

		got, err := repo.List(t.Context())

		require.NoError(t, err)
		assert.Empty(t, none)
		assert.Equal(t, []*user.User{first, second}, got)
	})

	t.Run("creates the default user once", func(t *testing.T) {
		repo := open(t)

		first, err := repo.EnsureDefault(t.Context())
		require.NoError(t, err)
		second, err := repo.EnsureDefault(t.Context())
		require.NoError(t, err)

		assert.True(t, id.HasPrefix(first.ID, "usr"))
		assert.Equal(t, user.DefaultName, first.Name)
		assert.WithinDuration(t, time.Now(), first.CreateTime, time.Minute)
		assert.Equal(t, first, second)
	})

	t.Run("creates one default user when callers race", func(t *testing.T) {
		repo := open(t)
		const callers = 16
		users := make([]*user.User, callers)
		errs := make([]error, callers)
		var wg sync.WaitGroup
		for i := range callers {
			wg.Go(func() { users[i], errs[i] = repo.EnsureDefault(t.Context()) })
		}
		wg.Wait()

		require.NoError(t, errors.Join(errs...))
		for _, got := range users[1:] {
			assert.Equal(t, users[0], got)
		}
	})

	t.Run("keeps the first user as the default one", func(t *testing.T) {
		repo := open(t)
		first, err := repo.Create(t.Context(), "maxime")
		require.NoError(t, err)
		_, err = repo.Create(t.Context(), "someone")
		require.NoError(t, err)

		got, err := repo.EnsureDefault(t.Context())

		require.NoError(t, err)
		assert.Equal(t, first, got)
	})

	t.Run("creates and gets a user", func(t *testing.T) {
		repo := open(t)

		created, err := repo.Create(t.Context(), "maxime")
		require.NoError(t, err)
		got, err := repo.Get(t.Context(), created.ID)
		require.NoError(t, err)

		assert.True(t, id.HasPrefix(created.ID, "usr"))
		assert.Equal(t, "maxime", created.Name)
		assert.Equal(t, created, got)
	})

	t.Run("gives each user its own identifier", func(t *testing.T) {
		repo := open(t)

		first, err := repo.Create(t.Context(), "a")
		require.NoError(t, err)
		second, err := repo.Create(t.Context(), "a")
		require.NoError(t, err)

		assert.NotEqual(t, first.ID, second.ID)
	})

	t.Run("does not find an unknown user", func(t *testing.T) {
		_, err := open(t).Get(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz")

		require.ErrorIs(t, err, user.ErrNotFound)
	})
}
