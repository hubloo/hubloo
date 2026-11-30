// Package sqlite keeps the import settings of the users of this machine in the SQLite database of
// the service.
package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"go.uber.org/fx"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/importer"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
)

// Module provides the SettingsRepository of the database.
var Module = fx.Module("importer.sqlite", fx.Provide(New))

type repository struct {
	db *sql.DB
}

// New returns the SettingsRepository stored in db.
func New(db *sql.DB) importer.SettingsRepository {
	return &repository{db: db}
}

func (r *repository) Get(ctx context.Context, userID string) (importer.Settings, error) {
	if err := store.Outside(ctx); err != nil {
		return importer.Settings{}, err
	}
	var (
		settings importer.Settings
		imported int64
		followed int64
	)
	err := r.db.QueryRowContext(ctx, `SELECT import_existing, auto_import, existing_imported_at, followed_at
		FROM machine_user_settings WHERE user_id = ?`, userID).
		Scan(&settings.ImportExisting, &settings.AutoImport, &imported, &followed)
	if errors.Is(err, sql.ErrNoRows) {
		return importer.DefaultSettings, nil
	}
	if err != nil {
		return importer.Settings{}, fmt.Errorf("read the settings: %w", err)
	}
	settings.ExistingImportedAt = unix(imported)
	settings.FollowedAt = unix(followed)
	return settings, nil
}

func (r *repository) Put(ctx context.Context, userID string, settings importer.Settings) error {
	if err := store.Outside(ctx); err != nil {
		return err
	}
	_, err := r.db.ExecContext(ctx, `INSERT INTO machine_user_settings
		(user_id, import_existing, auto_import, existing_imported_at, followed_at, updated_at)
		VALUES (?, ?, ?, ?, ?, ?)
		ON CONFLICT (user_id) DO UPDATE SET import_existing = excluded.import_existing,
			auto_import = excluded.auto_import, existing_imported_at = excluded.existing_imported_at,
			followed_at = excluded.followed_at, updated_at = excluded.updated_at`,
		userID, settings.ImportExisting, settings.AutoImport, nanos(settings.ExistingImportedAt),
		nanos(settings.FollowedAt), time.Now().UnixNano())
	if database.IsForeignKeyViolation(err) {
		return fmt.Errorf("user %s: %w", userID, user.ErrNotFound)
	}
	if err != nil {
		return fmt.Errorf("store the settings: %w", err)
	}
	return nil
}

// nanos stores a time as Unix nanoseconds, 0 for the zero time.
func nanos(t time.Time) int64 {
	if t.IsZero() {
		return 0
	}
	return t.UnixNano()
}

// unix reads a time stored by nanos.
func unix(n int64) time.Time {
	if n == 0 {
		return time.Time{}
	}
	return time.Unix(0, n).UTC()
}
