package usertest

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/user"
)

// Repositories are the repositories the contract of the removal of a user runs against, sharing
// one store.
type Repositories struct {
	Users    user.UserRepository
	Sessions session.SessionRepository
}

// RunRemoval runs the contract of the removal of a user against the repositories open returns,
// each set new and empty: the conversations of a user removed join those the default user deleted.
func RunRemoval(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("gives the conversations of a user removed to the default user", func(t *testing.T) {
		repos := open(t)
		def, err := repos.Users.EnsureDefault(t.Context())
		require.NoError(t, err)
		person, err := repos.Users.Create(t.Context(), "antoine")
		require.NoError(t, err)
		other, err := repos.Users.Create(t.Context(), "leo")
		require.NoError(t, err)
		conversation(t, repos.Sessions, person.ID, "conv-live")
		deleted := conversation(t, repos.Sessions, person.ID, "conv-deleted")
		_, err = repos.Sessions.Delete(t.Context(), person.ID, deleted)
		require.NoError(t, err)
		conversation(t, repos.Sessions, other.ID, "conv-other")

		require.NoError(t, repos.Users.Remove(t.Context(), person.ID))

		for _, id := range []string{"conv-live", "conv-deleted"} {
			given, err := repos.Sessions.ConversationDeleted(t.Context(), def.ID, id)
			require.NoError(t, err)
			assert.True(t, given, id)
		}
		kept, err := repos.Sessions.ConversationDeleted(t.Context(), def.ID, "conv-other")
		require.NoError(t, err)
		assert.False(t, kept, "nobody else's")
		held, err := repos.Sessions.ConversationHeldByOthers(t.Context(), def.ID, "conv-deleted")
		require.NoError(t, err)
		assert.True(t, held, "the records of the user removed still count")
	})

	t.Run("gives nothing when the removal is refused", func(t *testing.T) {
		repos := open(t)
		def, err := repos.Users.EnsureDefault(t.Context())
		require.NoError(t, err)
		conversation(t, repos.Sessions, def.ID, "conv-default")

		require.ErrorIs(t, repos.Users.Remove(t.Context(), def.ID), user.ErrDefaultUser)
		require.ErrorIs(t, repos.Users.Remove(t.Context(), unknownUser), user.ErrNotFound)

		deleted, err := repos.Sessions.ConversationDeleted(t.Context(), def.ID, "conv-default")
		require.NoError(t, err)
		assert.False(t, deleted)
	})
}

// conversation creates a session of the user that holds the conversation conversationID, and
// returns its identifier.
func conversation(t *testing.T, sessions session.SessionRepository, userID, conversationID string) string {
	t.Helper()
	s := &hubloov1.Session{Kind: "claude_code"}
	require.NoError(t, sessions.Create(t.Context(), userID, s))
	require.NoError(t, sessions.SetExecutorSessionID(t.Context(), userID, s.GetId(), conversationID))
	return s.GetId()
}
