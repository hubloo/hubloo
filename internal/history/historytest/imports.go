package historytest

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
)

// ImportRepositories are the repositories the contract of an ImportRepository runs against,
// sharing one store.
type ImportRepositories struct {
	Users    user.UserRepository
	Sessions session.SessionRepository
	Imports  history.ImportRepository
}

// ImportRepositoryContract is the suite every ImportRepository passes, against the repositories
// open returns, each set new and empty.
func ImportRepositoryContract(t *testing.T, open func(t *testing.T) ImportRepositories) {
	t.Helper()

	t.Run("knows no import of a session never imported", func(t *testing.T) {
		repos, owner, sessionID := setUpImports(t, open)

		_, err := repos.Imports.Get(t.Context(), owner, sessionID)

		require.ErrorIs(t, err, history.ErrImportNotFound)
	})

	t.Run("keeps the state of an import and replaces it", func(t *testing.T) {
		repos, owner, sessionID := setUpImports(t, open)
		first := history.ImportState{SessionID: sessionID, Cursor: history.Cursor{"": 3}, Size: 10, Title: "First"}
		last := history.ImportState{
			SessionID: sessionID, Cursor: history.Cursor{"": 5, "agent-1": 2},
			Open: map[string]string{"toolu_1": "itm_1"}, Path: "/history/a.jsonl", Size: 12, Title: "Last",
		}

		require.NoError(t, repos.Imports.Put(t.Context(), owner, first))
		require.NoError(t, repos.Imports.Put(t.Context(), owner, last))
		got, err := repos.Imports.Get(t.Context(), owner, sessionID)

		require.NoError(t, err)
		assert.Equal(t, last, got)
	})

	t.Run("keeps an import that read nothing yet", func(t *testing.T) {
		repos, owner, sessionID := setUpImports(t, open)

		require.NoError(t, repos.Imports.Put(t.Context(), owner, history.ImportState{SessionID: sessionID}))
		got, err := repos.Imports.Get(t.Context(), owner, sessionID)

		require.NoError(t, err)
		assert.Empty(t, got.Cursor)
		assert.Empty(t, got.Open)
	})

	t.Run("forgets an import", func(t *testing.T) {
		repos, owner, sessionID := setUpImports(t, open)
		require.NoError(t, repos.Imports.Put(t.Context(), owner, history.ImportState{SessionID: sessionID, Size: 1}))

		require.NoError(t, repos.Imports.Delete(t.Context(), owner, sessionID))
		require.NoError(t, repos.Imports.Delete(t.Context(), owner, sessionID))
		_, err := repos.Imports.Get(t.Context(), owner, sessionID)

		require.ErrorIs(t, err, history.ErrImportNotFound)
	})

	t.Run("keeps the imports of the user apart", func(t *testing.T) {
		repos, owner, sessionID := setUpImports(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		state := history.ImportState{SessionID: sessionID, Size: 1, Title: "Mine"}
		require.NoError(t, repos.Imports.Put(t.Context(), owner, state))

		_, err = repos.Imports.Get(t.Context(), other.ID, sessionID)
		require.ErrorIs(t, err, history.ErrImportNotFound)
		require.ErrorIs(t, repos.Imports.Put(t.Context(), other.ID, history.ImportState{SessionID: sessionID}), session.ErrNotFound)
		require.NoError(t, repos.Imports.Delete(t.Context(), other.ID, sessionID))
		got, err := repos.Imports.Get(t.Context(), owner, sessionID)

		require.NoError(t, err)
		assert.Equal(t, "Mine", got.Title)
	})

	t.Run("refuses the import of a session that does not exist", func(t *testing.T) {
		repos, owner, _ := setUpImports(t, open)

		err := repos.Imports.Put(t.Context(), owner, history.ImportState{SessionID: "ses_01jzzzzzzzzzzzzzzzzzzzzzzz"})

		require.ErrorIs(t, err, session.ErrNotFound)
	})

	t.Run("refuses the ctx of a unit of work", func(t *testing.T) {
		repos, owner, sessionID := setUpImports(t, open)
		ctx := store.ContextInTx(t.Context())

		_, err := repos.Imports.Get(ctx, owner, sessionID)
		require.ErrorIs(t, err, store.ErrNested)
		require.ErrorIs(t, repos.Imports.Put(ctx, owner, history.ImportState{SessionID: sessionID}), store.ErrNested)
		require.ErrorIs(t, repos.Imports.Delete(ctx, owner, sessionID), store.ErrNested)
	})
}

func setUpImports(t *testing.T, open func(t *testing.T) ImportRepositories) (ImportRepositories, string, string) {
	t.Helper()
	repos := open(t)
	owner, err := repos.Users.EnsureDefault(t.Context())
	require.NoError(t, err)
	s := ImportedSession()
	require.NoError(t, repos.Sessions.Create(t.Context(), owner.ID, s))
	return repos, owner.ID, s.GetId()
}

// ImportedSession returns a session as an import creates it, not stored yet.
func ImportedSession() *hubloov1.Session {
	return &hubloov1.Session{Kind: "claude_code", Imported: true, Archived: true, Cwd: "/work/a", Title: "First"}
}
