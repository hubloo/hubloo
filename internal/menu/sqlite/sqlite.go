// Package sqlite keeps the menus of the agents in the SQLite database of the service.
package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"go.uber.org/fx"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/menu"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
)

// Module provides the MenuRepository of the database.
var Module = fx.Module("menu.sqlite", fx.Provide(New))

type repository struct {
	db *sql.DB
}

// New returns the MenuRepository stored in db.
func New(db *sql.DB) menu.MenuRepository {
	return &repository{db: db}
}

func (r *repository) Get(ctx context.Context, userID, key string) (menu.Menu, error) {
	if err := store.Outside(ctx); err != nil {
		return menu.Menu{}, err //nolint:wrapcheck // the sentinel of the store
	}
	got := menu.Menu{Key: key}
	var refreshedAt int64
	err := r.db.QueryRowContext(ctx, "SELECT data, refreshed_at FROM menus WHERE user_id = ? AND key = ?", userID, key).
		Scan(&got.Data, &refreshedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return menu.Menu{}, menu.ErrNotFound
	}
	if err != nil {
		return menu.Menu{}, fmt.Errorf("read the menu: %w", err)
	}
	got.RefreshedAt = time.Unix(0, refreshedAt).UTC()
	return got, nil
}

func (r *repository) Put(ctx context.Context, userID string, m menu.Menu) error {
	if err := store.Outside(ctx); err != nil {
		return err //nolint:wrapcheck // the sentinel of the store
	}
	data := m.Data
	if data == nil {
		data = []byte{}
	}
	_, err := r.db.ExecContext(ctx, `INSERT INTO menus (user_id, key, data, refreshed_at) VALUES (?, ?, ?, ?)
		ON CONFLICT (user_id, key) DO UPDATE SET data = excluded.data, refreshed_at = excluded.refreshed_at`,
		userID, m.Key, data, m.RefreshedAt.UnixNano())
	if database.IsForeignKeyViolation(err) {
		return fmt.Errorf("user %s: %w", userID, user.ErrNotFound)
	}
	if err != nil {
		return fmt.Errorf("keep the menu: %w", err)
	}
	return nil
}

func (r *repository) Prune(ctx context.Context, userID string, before time.Time) (int64, error) {
	if err := store.Outside(ctx); err != nil {
		return 0, err //nolint:wrapcheck // the sentinel of the store
	}
	result, err := r.db.ExecContext(ctx, "DELETE FROM menus WHERE user_id = ? AND refreshed_at < ?", userID, before.UnixNano())
	if err != nil {
		return 0, fmt.Errorf("prune the menus: %w", err)
	}
	n, err := result.RowsAffected()
	if err != nil {
		return 0, fmt.Errorf("prune the menus: %w", err)
	}
	return n, nil
}
