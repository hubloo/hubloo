// Package sqlite stores the users and their keys in the SQLite database of the service.
package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Module provides the UserRepository and the KeyRepository of the database.
var Module = fx.Module("user.sqlite", fx.Provide(New, NewKeyRepository))

type repository struct {
	db *sql.DB
}

// New returns the UserRepository stored in db.
func New(db *sql.DB) user.UserRepository {
	return &repository{db: db}
}

// EnsureDefault looks for the first user and creates it in the same transaction, so two callers
// starting together end up with the same user.
func (r *repository) EnsureDefault(ctx context.Context) (*user.User, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, fmt.Errorf("begin: %w", err)
	}
	defer func() { _ = tx.Rollback() }()
	found, err := scan(tx.QueryRowContext(ctx,
		"SELECT id, name, created_at FROM users ORDER BY created_at, id LIMIT 1").Scan)
	if err == nil {
		return found, nil
	}
	if !errors.Is(err, user.ErrNotFound) {
		return nil, err
	}
	created, err := insert(ctx, tx.ExecContext, user.DefaultName)
	if err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, fmt.Errorf("create the default user: %w", err)
	}
	return created, nil
}

func (r *repository) Create(ctx context.Context, name string) (*user.User, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	return insert(ctx, r.db.ExecContext, name)
}

func (r *repository) Get(ctx context.Context, userID string) (*user.User, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	return scan(r.db.QueryRowContext(ctx, "SELECT id, name, created_at FROM users WHERE id = ?", userID).Scan)
}

func (r *repository) List(ctx context.Context) ([]*user.User, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	rows, err := r.db.QueryContext(ctx, "SELECT id, name, created_at FROM users ORDER BY created_at, id")
	if err != nil {
		return nil, fmt.Errorf("list the users: %w", err)
	}
	defer func() { _ = rows.Close() }()
	var users []*user.User
	for rows.Next() {
		found, err := scan(rows.Scan)
		if err != nil {
			return nil, err
		}
		users = append(users, found)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("list the users: %w", err)
	}
	return users, nil
}

// insert creates a user through the ExecContext of a *sql.DB or a *sql.Tx.
func insert(ctx context.Context, exec func(context.Context, string, ...any) (sql.Result, error), name string) (*user.User, error) {
	userID, err := id.New("usr")
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	created := &user.User{ID: userID, Name: name, CreateTime: time.Now().UTC()}
	if _, err := exec(ctx, "INSERT INTO users (id, name, created_at) VALUES (?, ?, ?)",
		created.ID, created.Name, created.CreateTime.UnixNano()); err != nil {
		return nil, fmt.Errorf("create a user: %w", err)
	}
	return created, nil
}

// scan reads a user through the Scan of a *sql.Row or a *sql.Rows.
func scan(row func(dest ...any) error) (*user.User, error) {
	var (
		found   user.User
		created int64
	)
	err := row(&found.ID, &found.Name, &created)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, user.ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("read a user: %w", err)
	}
	found.CreateTime = time.Unix(0, created).UTC()
	return &found, nil
}

// outside refuses, with store.ErrNested, the ctx of a unit of work given to the repository outside
// it: its statements would wait for the transaction of the unit of work, which waits for them.
func (r *repository) outside(ctx context.Context) error {
	return store.Outside(ctx)
}
