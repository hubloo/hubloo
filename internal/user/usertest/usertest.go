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
		second, err := repo.Create(t.Context(), "b")
		require.NoError(t, err)

		assert.NotEqual(t, first.ID, second.ID)
	})

	t.Run("does not find an unknown user", func(t *testing.T) {
		_, err := open(t).Get(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz")

		require.ErrorIs(t, err, user.ErrNotFound)
	})

	t.Run("finds a user by name", func(t *testing.T) {
		repo := open(t)
		_, err := repo.EnsureDefault(t.Context())
		require.NoError(t, err)
		created, err := repo.Create(t.Context(), "antoine")
		require.NoError(t, err)

		got, err := repo.FindByName(t.Context(), "antoine")
		require.NoError(t, err)
		_, missing := repo.FindByName(t.Context(), "Antoine")

		assert.Equal(t, created, got)
		require.ErrorIs(t, missing, user.ErrNotFound, "names are compared as they are written")
	})

	t.Run("refuses a name another user goes by", func(t *testing.T) {
		repo := open(t)
		def, err := repo.EnsureDefault(t.Context())
		require.NoError(t, err)
		_, err = repo.Create(t.Context(), "antoine")
		require.NoError(t, err)

		_, again := repo.Create(t.Context(), "antoine")
		_, taken := repo.Create(t.Context(), def.Name)

		require.ErrorIs(t, again, user.ErrNameTaken)
		require.ErrorIs(t, taken, user.ErrNameTaken)
		users, err := repo.List(t.Context())
		require.NoError(t, err)
		assert.Len(t, users, 2)
	})

	t.Run("creates one user of a name when callers race", func(t *testing.T) {
		repo := open(t)
		const callers = 8
		errs := make([]error, callers)
		var wg sync.WaitGroup
		for i := range callers {
			wg.Go(func() { _, errs[i] = repo.Create(t.Context(), "antoine") })
		}
		wg.Wait()

		created := 0
		for _, err := range errs {
			if err == nil {
				created++
				continue
			}
			require.ErrorIs(t, err, user.ErrNameTaken)
		}
		assert.Equal(t, 1, created)
	})

	t.Run("removes a user, whom nothing finds from then on", func(t *testing.T) {
		repo := open(t)
		def, err := repo.EnsureDefault(t.Context())
		require.NoError(t, err)
		removed, err := repo.Create(t.Context(), "antoine")
		require.NoError(t, err)
		kept, err := repo.Create(t.Context(), "leo")
		require.NoError(t, err)

		require.NoError(t, repo.Remove(t.Context(), removed.ID))

		_, err = repo.Get(t.Context(), removed.ID)
		require.ErrorIs(t, err, user.ErrNotFound)
		_, err = repo.FindByName(t.Context(), "antoine")
		require.ErrorIs(t, err, user.ErrNotFound)
		users, err := repo.List(t.Context())
		require.NoError(t, err)
		assert.Equal(t, []*user.User{def, kept}, users)
		got, err := repo.EnsureDefault(t.Context())
		require.NoError(t, err)
		assert.Equal(t, def, got)
		require.ErrorIs(t, repo.Remove(t.Context(), removed.ID), user.ErrNotFound, "removed once")
	})

	t.Run("frees the name of a user removed", func(t *testing.T) {
		repo := open(t)
		_, err := repo.EnsureDefault(t.Context())
		require.NoError(t, err)
		first, err := repo.Create(t.Context(), "antoine")
		require.NoError(t, err)
		require.NoError(t, repo.Remove(t.Context(), first.ID))

		second, err := repo.Create(t.Context(), "antoine")
		require.NoError(t, err)
		got, err := repo.FindByName(t.Context(), "antoine")
		require.NoError(t, err)

		assert.NotEqual(t, first.ID, second.ID)
		assert.Equal(t, second, got)
	})

	t.Run("never removes the default user", func(t *testing.T) {
		repo := open(t)
		def, err := repo.EnsureDefault(t.Context())
		require.NoError(t, err)

		require.ErrorIs(t, repo.Remove(t.Context(), def.ID), user.ErrDefaultUser)

		got, err := repo.Get(t.Context(), def.ID)
		require.NoError(t, err)
		assert.Equal(t, def, got)
	})

	t.Run("does not remove an unknown user", func(t *testing.T) {
		repo := open(t)
		require.ErrorIs(t, repo.Remove(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz"), user.ErrNotFound)
		_, err := repo.EnsureDefault(t.Context())
		require.NoError(t, err)

		require.ErrorIs(t, repo.Remove(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz"), user.ErrNotFound)
	})
}
