// Package sqlite opens the database of the service: one SQLite file, encrypted whole with the key
// of the service, whose schema is migrated when the service starts.
package sqlite

import (
	"context"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"io/fs"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/ncruces/go-sqlite3"
	"github.com/ncruces/go-sqlite3/driver"
	"github.com/ncruces/go-sqlite3/ext/fts5"
	_ "github.com/ncruces/go-sqlite3/vfs/adiantum" // registers the encrypting VFS
	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/database/migrations"
	"github.com/hubloo/hubloo/internal/datadir"
	"github.com/hubloo/hubloo/internal/keystore"
)

// Module provides the database of the data directory, opened and migrated when the service starts
// and closed when it stops.
var Module = fx.Module("database",
	fx.Provide(NewDatabase),
	// Opening the database at start, even before a repository needs it, fails a bad key or a
	// broken migration at once rather than on the first request.
	fx.Invoke(func(*sql.DB) {}),
)

// busyTimeout is how long a connection waits for another one to release the database: long enough
// to outlast a burst of writes, since a write that fails is lost
// (docs/conventions/persistence.md).
const busyTimeout = time.Minute

// NewDatabase returns the database of the data directory, encrypted with the key of keys. The
// connection opens when the service starts, which also applies the migrations; the Lock keeps a
// second service from migrating the database under the first.
func NewDatabase(lc fx.Lifecycle, cfg config.Config, _ datadir.Lock, keys keystore.KeyStore, log zerolog.Logger) (*sql.DB, error) {
	// Fx gives constructors no context; reading a key is fast and local.
	key, err := keys.Key(context.Background())
	if err != nil {
		return nil, fmt.Errorf("read the key of the database: %w", err)
	}
	db, err := connect(cfg.DatabasePath(), key)
	if err != nil {
		return nil, err
	}
	lc.Append(fx.Hook{
		OnStart: func(ctx context.Context) error {
			if err := prepare(cfg.DatabasePath()); err != nil {
				return err
			}
			if err := db.PingContext(ctx); err != nil {
				return fmt.Errorf("open the database: %w", err)
			}
			applied, err := Migrate(ctx, db, migrations.SQLite)
			if err != nil {
				return err
			}
			if len(applied) > 0 {
				log.Info().Strs("migrations", applied).Msg("database migrated")
			}
			return nil
		},
		OnStop: func(context.Context) error {
			if err := db.Close(); err != nil {
				return fmt.Errorf("close the database: %w", err)
			}
			return nil
		},
	})
	return db, nil
}

// Open opens the database at path, encrypted with key, and checks the key reads it.
func Open(ctx context.Context, path string, key []byte) (*sql.DB, error) {
	if err := prepare(path); err != nil {
		return nil, err
	}
	db, err := connect(path, key)
	if err != nil {
		return nil, err
	}
	if err := db.PingContext(ctx); err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("open the database: %w", err)
	}
	return db, nil
}

// prepare creates the directory of the database and the database itself for their owner only, and
// takes back those an earlier start left wider. The journal and the WAL take the mode of the
// database; the shared memory of the WAL does not, which restrict handles.
func prepare(path string) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create the directory of the database: %w", err)
	}
	if err := os.Chmod(dir, 0o700); err != nil { //nolint:gosec // a directory needs its x bit to be opened
		return fmt.Errorf("restrict the directory of the database: %w", err)
	}
	f, err := os.OpenFile(filepath.Clean(path), os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		return fmt.Errorf("create the database: %w", err)
	}
	if err := f.Chmod(0o600); err != nil {
		_ = f.Close()
		return fmt.Errorf("restrict the database: %w", err)
	}
	if err := f.Close(); err != nil {
		return fmt.Errorf("create the database: %w", err)
	}
	return restrict(path)
}

// restrict gives the shared memory of the WAL to the owner of the database alone. SQLite creates it
// with the default mode of the process rather than the mode of the database, and deletes it when
// the last connection closes, so every new connection restricts it once it has opened it.
func restrict(path string) error {
	if err := os.Chmod(path+"-shm", 0o600); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return fmt.Errorf("restrict the shared memory of the database: %w", err)
	}
	return nil
}

// connect returns a pool whose connections, once opened, decrypt the file with key and set up the
// options the repositories rely on.
func connect(path string, key []byte) (*sql.DB, error) {
	if len(key) != keystore.KeySize {
		return nil, fmt.Errorf("the key of the database: %w", keystore.ErrInvalidKey)
	}
	// The key goes through a pragma rather than the URI, which the VFS would let any code read.
	keyPragma := "PRAGMA hexkey = '" + hex.EncodeToString(key) + "'"
	// _txlock=immediate makes every transaction take the write lock when it begins: a transaction
	// that reads then writes (a position, a sequence) never sees another writer commit in between.
	// SQLite decodes %20 in a URI, not the + of a form.
	query := strings.ReplaceAll(url.Values{
		"vfs": {"adiantum"}, "modeof": {path}, "_txlock": {"immediate"},
	}.Encode(), "+", "%20")
	dsn := (&url.URL{Scheme: "file", OmitHost: true, Path: path, RawQuery: query}).String()
	db, err := driver.Open(dsn, func(c *sqlite3.Conn) error {
		if err := c.Exec(keyPragma); err != nil {
			return fmt.Errorf("give the key: %w", err)
		}
		// Reading the schema checks the key: a wrong one reads noise instead of a database.
		if err := c.Exec("SELECT count(*) FROM sqlite_schema"); err != nil {
			return fmt.Errorf("read the database: %w", err)
		}
		// synchronous = FULL syncs the WAL on every commit. With NORMAL, a power loss may undo
		// the last commits: the sequence of a lost event would be given again to another event,
		// and a client that saw the first one would skip the second without noticing a gap.
		// secure_delete overwrites what a delete frees, so a deleted session leaves nothing in the
		// free pages of the file.
		if err := c.Exec(fmt.Sprintf(
			"PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL; PRAGMA foreign_keys = ON; "+
				"PRAGMA busy_timeout = %d; PRAGMA temp_store = MEMORY; PRAGMA secure_delete = ON",
			busyTimeout.Milliseconds())); err != nil {
			return fmt.Errorf("set up the connection: %w", err)
		}
		// A read opens the WAL, and with it the shared memory, even on a database that has just
		// switched to WAL.
		if err := c.Exec("SELECT count(*) FROM sqlite_schema"); err != nil {
			return fmt.Errorf("open the WAL: %w", err)
		}
		if err := restrict(path); err != nil {
			return err
		}
		if err := registerFunctions(c); err != nil {
			return err
		}
		return fts5.Register(c) //nolint:wrapcheck // registers a module, only fails out of memory
	})
	if err != nil {
		return nil, fmt.Errorf("open the database: %w", err)
	}
	return db, nil
}

// ErrUnknownMigration is returned by Migrate when the database recorded a migration the build does
// not have: a newer service migrated it, and this one would misread its schema.
var ErrUnknownMigration = errors.New("UNKNOWN_MIGRATION")

// Migrate applies, in the order of their names, the *.sql files of the sqlite folder of fsys that
// the database has not recorded yet, each in its own transaction, and returns those it applied. It
// applies nothing and fails with ErrUnknownMigration when the database recorded a migration fsys
// does not hold.
func Migrate(ctx context.Context, db *sql.DB, fsys fs.FS) ([]string, error) {
	if _, err := db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS schema_migrations (
		version TEXT NOT NULL PRIMARY KEY,
		applied_at INTEGER NOT NULL
	) STRICT`); err != nil {
		return nil, fmt.Errorf("create the table of the migrations: %w", err)
	}
	names, err := fs.Glob(fsys, "sqlite/*.sql")
	if err != nil {
		return nil, fmt.Errorf("list the migrations: %w", err)
	}
	slices.Sort(names)
	versions := make([]string, len(names))
	for i, name := range names {
		versions[i] = strings.TrimSuffix(path.Base(name), ".sql")
	}
	if err := refuseUnknown(ctx, db, versions); err != nil {
		return nil, err
	}
	var applied []string
	for _, name := range names {
		version := strings.TrimSuffix(path.Base(name), ".sql")
		done, err := migrate(ctx, db, fsys, name, version)
		if err != nil {
			return applied, fmt.Errorf("apply the migration %s: %w", version, err)
		}
		if done {
			applied = append(applied, version)
		}
	}
	return applied, nil
}

// migrate applies one migration unless the database recorded it, and tells whether it did.
func migrate(ctx context.Context, db *sql.DB, fsys fs.FS, name, version string) (bool, error) {
	script, err := fs.ReadFile(fsys, name)
	if err != nil {
		return false, fmt.Errorf("read: %w", err)
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return false, fmt.Errorf("begin: %w", err)
	}
	defer func() { _ = tx.Rollback() }()
	var found int
	err = tx.QueryRowContext(ctx, "SELECT 1 FROM schema_migrations WHERE version = ?", version).Scan(&found)
	if err == nil {
		return false, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return false, fmt.Errorf("look it up: %w", err)
	}
	if _, err := tx.ExecContext(ctx, string(script)); err != nil {
		return false, fmt.Errorf("run: %w", err)
	}
	if _, err := tx.ExecContext(ctx, "INSERT INTO schema_migrations (version, applied_at) VALUES (?, ?)",
		version, time.Now().UnixNano()); err != nil {
		return false, fmt.Errorf("record: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return false, fmt.Errorf("commit: %w", err)
	}
	return true, nil
}

// refuseUnknown fails when the database recorded a migration missing from versions.
func refuseUnknown(ctx context.Context, db *sql.DB, versions []string) error {
	rows, err := db.QueryContext(ctx, "SELECT version FROM schema_migrations ORDER BY version")
	if err != nil {
		return fmt.Errorf("list the applied migrations: %w", err)
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var version string
		if err := rows.Scan(&version); err != nil {
			return fmt.Errorf("list the applied migrations: %w", err)
		}
		if !slices.Contains(versions, version) {
			return fmt.Errorf("the database holds the migration %s, which this build does not know: %w", version, ErrUnknownMigration)
		}
	}
	if err := rows.Err(); err != nil {
		return fmt.Errorf("list the applied migrations: %w", err)
	}
	return nil
}
