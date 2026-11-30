// Package commandtest is the contract every CommandLog passes.
package commandtest

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/command"
	"github.com/hubloo/hubloo/internal/user"
)

// Repositories are the repositories the contract runs against, sharing one store.
type Repositories struct {
	Users    user.UserRepository
	Commands command.CommandLog
}

// Run runs the contract against the repositories open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("records a new command once", func(t *testing.T) {
		repos, owner := setUp(t, open)

		fresh, result, err := repos.Commands.Record(t.Context(), owner, "ses_1", "cmd_1", "first")
		require.NoError(t, err)
		again, recorded, err := repos.Commands.Record(t.Context(), owner, "ses_1", "cmd_1", "second")
		require.NoError(t, err)

		assert.True(t, fresh)
		assert.Equal(t, "first", result)
		assert.False(t, again)
		assert.Equal(t, "first", recorded)
	})

	t.Run("tells the commands of each session apart", func(t *testing.T) {
		repos, owner := setUp(t, open)
		_, _, err := repos.Commands.Record(t.Context(), owner, "ses_1", "cmd_1", "")
		require.NoError(t, err)

		other, _, err := repos.Commands.Record(t.Context(), owner, "ses_2", "cmd_1", "")
		require.NoError(t, err)
		creation, _, err := repos.Commands.Record(t.Context(), owner, "", "cmd_1", "ses_3")
		require.NoError(t, err)

		assert.True(t, other)
		assert.True(t, creation)
	})

	t.Run("forgets a command so that it can be given again", func(t *testing.T) {
		repos, owner := setUp(t, open)
		_, _, err := repos.Commands.Record(t.Context(), owner, "ses_1", "cmd_1", "first")
		require.NoError(t, err)

		require.NoError(t, repos.Commands.Forget(t.Context(), owner, "ses_1", "cmd_1"))
		require.NoError(t, repos.Commands.Forget(t.Context(), owner, "ses_1", "cmd_unknown"))
		fresh, result, err := repos.Commands.Record(t.Context(), owner, "ses_1", "cmd_1", "second")

		require.NoError(t, err)
		assert.True(t, fresh)
		assert.Equal(t, "second", result)
	})

	t.Run("prunes the commands of the user recorded before a time", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		_, _, err = repos.Commands.Record(t.Context(), owner, "ses_1", "cmd_old", "")
		require.NoError(t, err)
		_, _, err = repos.Commands.Record(t.Context(), other.ID, "ses_1", "cmd_theirs", "")
		require.NoError(t, err)

		none, err := repos.Commands.Prune(t.Context(), owner, time.Now().Add(-time.Hour))
		require.NoError(t, err)
		pruned, err := repos.Commands.Prune(t.Context(), owner, time.Now().Add(time.Hour))
		require.NoError(t, err)
		again, _, err := repos.Commands.Record(t.Context(), owner, "ses_1", "cmd_old", "")
		require.NoError(t, err)
		theirs, _, err := repos.Commands.Record(t.Context(), other.ID, "ses_1", "cmd_theirs", "")
		require.NoError(t, err)

		assert.Zero(t, none)
		assert.Equal(t, int64(1), pruned)
		assert.True(t, again, "a pruned command applies again")
		assert.False(t, theirs, "the commands of another user stay")
	})

	t.Run("refuses a command of an unknown user", func(t *testing.T) {
		repos, _ := setUp(t, open)

		_, _, err := repos.Commands.Record(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz", "ses_1", "cmd_1", "")

		require.ErrorIs(t, err, user.ErrNotFound)
	})

	t.Run("never mixes the commands of two users", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		_, _, err = repos.Commands.Record(t.Context(), owner, "ses_1", "cmd_1", "mine")
		require.NoError(t, err)

		require.NoError(t, repos.Commands.Forget(t.Context(), other.ID, "ses_1", "cmd_1"))
		theirs, result, err := repos.Commands.Record(t.Context(), other.ID, "ses_1", "cmd_1", "theirs")
		require.NoError(t, err)
		mine, recorded, err := repos.Commands.Record(t.Context(), owner, "ses_1", "cmd_1", "again")
		require.NoError(t, err)

		assert.True(t, theirs)
		assert.Equal(t, "theirs", result)
		assert.False(t, mine)
		assert.Equal(t, "mine", recorded)
	})
}

func setUp(t *testing.T, open func(t *testing.T) Repositories) (Repositories, string) {
	t.Helper()
	repos := open(t)
	owner, err := repos.Users.EnsureDefault(t.Context())
	require.NoError(t, err)
	return repos, owner.ID
}
