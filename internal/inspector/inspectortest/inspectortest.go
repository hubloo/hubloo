// Package inspectortest is the contract every LimitRepository passes.
package inspectortest

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	"github.com/hubloo/hubloo/internal/inspector"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
)

// Repositories are the repositories the contract runs against, sharing one store.
type Repositories struct {
	Users  user.UserRepository
	Limits inspector.LimitRepository
}

// Run runs the contract against the repositories open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("answers no limits to a user whose agents reported none", func(t *testing.T) {
		repos, owner := setUp(t, open)

		got, err := repos.Limits.Get(t.Context(), owner, "")

		require.NoError(t, err)
		assert.Empty(t, got)
	})

	t.Run("keeps the limits in their order and replaces them", func(t *testing.T) {
		repos, owner := setUp(t, open)
		first := []executor.Limit{
			{Kind: "seven_day", Fraction: 0.5, Status: executor.LimitAllowed},
			{Kind: "five_hour", Fraction: 0.25, Reset: time.Date(2026, 12, 1, 14, 0, 0, 1, time.UTC)},
			{Kind: "seven_day_opus", Fraction: 0.9, Status: executor.LimitWarning},
		}
		last := []executor.Limit{{Kind: "five_hour", Fraction: 1, Status: executor.LimitReached}}

		require.NoError(t, repos.Limits.Put(t.Context(), owner, "", first))
		kept, err := repos.Limits.Get(t.Context(), owner, "")
		require.NoError(t, err)
		assert.Equal(t, first, kept)
		require.NoError(t, repos.Limits.Put(t.Context(), owner, "", last))
		got, err := repos.Limits.Get(t.Context(), owner, "")

		require.NoError(t, err)
		assert.Equal(t, last, got)
	})

	t.Run("keeps the limits of the user apart", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		require.NoError(t, repos.Limits.Put(t.Context(), owner, "", []executor.Limit{{Kind: "five_hour", Fraction: 0.5}}))

		got, err := repos.Limits.Get(t.Context(), other.ID, "")

		require.NoError(t, err)
		assert.Empty(t, got)
	})

	t.Run("keeps the limits of each account apart", func(t *testing.T) {
		repos, owner := setUp(t, open)
		work := []executor.Limit{{Kind: "five_hour", Fraction: 0.9}}
		require.NoError(t, repos.Limits.Put(t.Context(), owner, "", []executor.Limit{{Kind: "five_hour", Fraction: 0.5}}))
		require.NoError(t, repos.Limits.Put(t.Context(), owner, "/Users/me/.claude-work", work))

		got, err := repos.Limits.Get(t.Context(), owner, "/Users/me/.claude-work")
		require.NoError(t, err)
		assert.Equal(t, work, got)
		require.NoError(t, repos.Limits.Put(t.Context(), owner, "/Users/me/.claude-work", nil))
		kept, err := repos.Limits.Get(t.Context(), owner, "")

		require.NoError(t, err)
		assert.Equal(t, []executor.Limit{{Kind: "five_hour", Fraction: 0.5}}, kept, "replacing one account leaves the other")
	})

	t.Run("refuses the limits of an unknown user", func(t *testing.T) {
		repos, _ := setUp(t, open)

		err := repos.Limits.Put(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz", "", []executor.Limit{{Kind: "five_hour"}})

		require.ErrorIs(t, err, user.ErrNotFound)
	})

	t.Run("refuses the ctx of a unit of work", func(t *testing.T) {
		repos, owner := setUp(t, open)
		ctx := store.ContextInTx(t.Context())

		_, err := repos.Limits.Get(ctx, owner, "")
		require.ErrorIs(t, err, store.ErrNested)
		require.ErrorIs(t, repos.Limits.Put(ctx, owner, "", nil), store.ErrNested)
	})
}

func setUp(t *testing.T, open func(t *testing.T) Repositories) (Repositories, string) {
	t.Helper()
	repos := open(t)
	owner, err := repos.Users.EnsureDefault(t.Context())
	require.NoError(t, err)
	return repos, owner.ID
}
