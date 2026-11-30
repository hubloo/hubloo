package sqlite

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestKeepPathsLeavesASessionClearedSinceItWasRead(t *testing.T) {
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	s := sessiontest.Full()
	require.NoError(t, sessionsqlite.New(db).Create(t.Context(), owner.ID, s))

	require.NoError(t, keepPaths(t.Context(), db, owner.ID, s.GetId(), []string{"/app/a.go"}))

	var count int
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT count(*) FROM session_paths").Scan(&count))
	assert.Zero(t, count)
}
