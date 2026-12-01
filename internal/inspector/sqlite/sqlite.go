// Package sqlite keeps the limits the agents of the users of this machine last reported in the
// SQLite database of the service.
package sqlite

import (
	"context"
	"database/sql"
	"fmt"
	"time"

	"go.uber.org/fx"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/executor"
	"github.com/hubloo/hubloo/internal/inspector"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
)

// Module provides the LimitRepository of the database.
var Module = fx.Module("inspector.sqlite", fx.Provide(New))

type repository struct {
	db *sql.DB
}

// New returns the LimitRepository stored in db.
func New(db *sql.DB) inspector.LimitRepository {
	return &repository{db: db}
}

func (r *repository) Get(ctx context.Context, userID, account string) ([]executor.Limit, error) {
	if err := store.Outside(ctx); err != nil {
		return nil, err
	}
	limits, err := r.get(ctx, userID, account)
	if err != nil {
		return nil, fmt.Errorf("read the limits: %w", err)
	}
	return limits, nil
}

func (r *repository) get(ctx context.Context, userID, account string) ([]executor.Limit, error) {
	rows, err := r.db.QueryContext(ctx, `SELECT kind, fraction, status, reset_at FROM user_limits
		WHERE user_id = ? AND account = ? ORDER BY position`, userID, account)
	if err != nil {
		return nil, err //nolint:wrapcheck // wrapped by Get
	}
	defer func() { _ = rows.Close() }()
	var limits []executor.Limit
	for rows.Next() {
		var (
			limit executor.Limit
			reset int64
		)
		if err := rows.Scan(&limit.Kind, &limit.Fraction, &limit.Status, &reset); err != nil {
			return nil, err //nolint:wrapcheck // wrapped by Get
		}
		if reset != 0 {
			limit.Reset = time.Unix(0, reset).UTC()
		}
		limits = append(limits, limit)
	}
	return limits, rows.Err() //nolint:wrapcheck // wrapped by Get
}

func (r *repository) Put(ctx context.Context, userID, account string, limits []executor.Limit) error {
	if err := store.Outside(ctx); err != nil {
		return err
	}
	err := r.put(ctx, userID, account, limits)
	if database.IsForeignKeyViolation(err) {
		return fmt.Errorf("user %s: %w", userID, user.ErrNotFound)
	}
	if err != nil {
		return fmt.Errorf("store the limits: %w", err)
	}
	return nil
}

// put replaces the rows of the user in one transaction, so that a reader never sees half of them.
func (r *repository) put(ctx context.Context, userID, account string, limits []executor.Limit) error {
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return err //nolint:wrapcheck // wrapped by Put
	}
	defer func() { _ = tx.Rollback() }()
	if _, err := tx.ExecContext(ctx, `DELETE FROM user_limits WHERE user_id = ? AND account = ?`, userID, account); err != nil {
		return err //nolint:wrapcheck // wrapped by Put
	}
	for position, limit := range limits {
		var reset int64
		if !limit.Reset.IsZero() {
			reset = limit.Reset.UnixNano()
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO user_limits
			(user_id, account, position, kind, fraction, status, reset_at) VALUES (?, ?, ?, ?, ?, ?, ?)`,
			userID, account, position, limit.Kind, limit.Fraction, limit.Status, reset); err != nil {
			return err //nolint:wrapcheck // wrapped by Put
		}
	}
	return tx.Commit() //nolint:wrapcheck // wrapped by Put
}
