// Package sqlitetest gives the tests of the SQLite repositories a database of their own.
package sqlitetest

import (
	"context"
	"crypto/rand"
	"database/sql"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/migrations"
	"github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/keystore"
)

// template is a database migrated once for the whole test binary: the file and the key that
// encrypts it.
type template struct {
	file []byte
	key  []byte
}

// migrated migrates the template the first time a test opens a database. The migrations, each a
// transaction synced to the disk, take most of the time of a test of a repository, and the race
// detector makes them tens of times slower: a copy of their result takes a fraction of it.
var migrated = sync.OnceValues(func() (template, error) {
	dir, err := os.MkdirTemp("", "sqlitetest")
	if err != nil {
		return template{}, fmt.Errorf("create the directory of the template: %w", err)
	}
	defer func() { _ = os.RemoveAll(dir) }()
	key := make([]byte, keystore.KeySize)
	_, _ = rand.Read(key)
	path := filepath.Join(dir, "hubloo.db")
	ctx := context.Background()
	db, err := sqlite.Open(ctx, path, key)
	if err != nil {
		return template{}, err
	}
	if _, err := sqlite.Migrate(ctx, db, migrations.SQLite); err != nil {
		_ = db.Close()
		return template{}, err
	}
	// The last connection that closes moves the WAL into the file and removes it: the file alone
	// holds the database.
	if err := db.Close(); err != nil {
		return template{}, fmt.Errorf("close the template: %w", err)
	}
	file, err := os.ReadFile(filepath.Clean(path))
	if err != nil {
		return template{}, fmt.Errorf("read the template: %w", err)
	}
	return template{file: file, key: key}, nil
})

// Open returns a new encrypted and migrated database in a temporary directory, closed at the end
// of the test: a copy of the template, which every database of the test binary shares its key with.
func Open(t *testing.T) *sql.DB {
	t.Helper()
	tmpl, err := migrated()
	require.NoError(t, err)
	path := filepath.Join(t.TempDir(), "hubloo.db")
	require.NoError(t, os.WriteFile(path, tmpl.file, 0o600))
	db, err := sqlite.Open(t.Context(), path, tmpl.key)
	require.NoError(t, err)
	t.Cleanup(func() { _ = db.Close() })
	return db
}
