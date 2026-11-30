// Package sqlitetest gives the tests of the SQLite repositories a database of their own.
package sqlitetest

import (
	"crypto/rand"
	"database/sql"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/migrations"
	"github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/keystore"
)

// Open returns a new encrypted and migrated database in a temporary directory, closed at the end
// of the test.
func Open(t *testing.T) *sql.DB {
	t.Helper()
	key := make([]byte, keystore.KeySize)
	_, _ = rand.Read(key)
	db, err := sqlite.Open(t.Context(), filepath.Join(t.TempDir(), "hubloo.db"), key)
	require.NoError(t, err)
	t.Cleanup(func() { _ = db.Close() })
	_, err = sqlite.Migrate(t.Context(), db, migrations.SQLite)
	require.NoError(t, err)
	return db
}
