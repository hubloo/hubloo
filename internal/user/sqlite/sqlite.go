// Package sqlite stores the users and their keys in the SQLite database of the service.
package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/database/sqlite"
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

// firstUser selects the first user, the default one.
const firstUser = "SELECT id, name, created_at FROM users ORDER BY created_at, id LIMIT 1"

// EnsureDefault reads the first user without a transaction: every request looks it up, and a
// transaction would wait for the write lock behind the longest write. Only when there is none yet
// does it create it, in a transaction that looks for it again, so two callers starting together end
// up with the same user. The first user is never removed (Remove).
func (r *repository) EnsureDefault(ctx context.Context) (*user.User, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	found, err := scan(r.db.QueryRowContext(ctx, firstUser).Scan)
	if !errors.Is(err, user.ErrNotFound) {
		return found, err
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, fmt.Errorf("begin: %w", err)
	}
	defer func() { _ = tx.Rollback() }()
	found, err = scan(tx.QueryRowContext(ctx, firstUser).Scan)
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
	return scan(r.db.QueryRowContext(ctx,
		"SELECT id, name, created_at FROM users WHERE id = ? AND deleted = 0", userID).Scan)
}

func (r *repository) FindByName(ctx context.Context, name string) (*user.User, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	return scan(r.db.QueryRowContext(ctx,
		"SELECT id, name, created_at FROM users WHERE name = ? AND deleted = 0", name).Scan)
}

// Remove marks the user deleted in a transaction that reads the first user first, so that the
// default user never goes, and in the same transaction gives the conversations of the user to the
// default user as deleted ones and deletes the keys, the spaces and the tasks of the user.
func (r *repository) Remove(ctx context.Context, userID string) error {
	if err := r.outside(ctx); err != nil {
		return err
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin: %w", err)
	}
	defer func() { _ = tx.Rollback() }()
	var first string
	err = tx.QueryRowContext(ctx, "SELECT id FROM users ORDER BY created_at, id LIMIT 1").Scan(&first)
	if errors.Is(err, sql.ErrNoRows) {
		return user.ErrNotFound
	}
	if err != nil {
		return fmt.Errorf("find the default user: %w", err)
	}
	if first == userID {
		return user.ErrDefaultUser
	}
	// The conversations of the user stay in the history of the executor, which the import of the
	// default user reads: the default user deletes them too. Only identifiers are copied; an
	// unknown user copies nothing, and the transaction is undone below.
	now := time.Now().UTC().UnixNano()
	if _, err := tx.ExecContext(ctx, `INSERT INTO deleted_conversations (user_id, executor_session_id, deleted_at)
		SELECT ?, executor_session_id, ? FROM sessions WHERE user_id = ? AND executor_session_id IS NOT NULL
		UNION
		SELECT ?, executor_session_id, ? FROM deleted_conversations WHERE user_id = ?
		ON CONFLICT DO NOTHING`,
		first, now, userID, first, now, userID); err != nil {
		return fmt.Errorf("give the conversations of the user to the default user: %w", err)
	}
	// A key added while the user was being removed goes with them.
	if _, err := tx.ExecContext(ctx, "DELETE FROM user_keys WHERE user_id = ?", userID); err != nil {
		return fmt.Errorf("delete the keys of the user: %w", err)
	}
	// The files of their artefacts, which nothing names any more, go as the service next starts.
	if _, err := tx.ExecContext(ctx, "DELETE FROM spaces WHERE user_id = ?", userID); err != nil {
		return fmt.Errorf("delete the spaces of the user: %w", err)
	}
	res, err := tx.ExecContext(ctx, "UPDATE users SET deleted = 1 WHERE id = ? AND deleted = 0", userID)
	if err != nil {
		return fmt.Errorf("remove a user: %w", err)
	}
	n, err := res.RowsAffected()
	if err != nil {
		return fmt.Errorf("remove a user: %w", err)
	}
	if n == 0 {
		return user.ErrNotFound
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("remove a user: %w", err)
	}
	return nil
}

func (r *repository) List(ctx context.Context) ([]*user.User, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	rows, err := r.db.QueryContext(ctx,
		"SELECT id, name, created_at FROM users WHERE deleted = 0 ORDER BY created_at, id")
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
		created.ID, created.Name, created.CreateTime.UnixNano()); sqlite.IsUniqueViolation(err) {
		return nil, user.ErrNameTaken
	} else if err != nil {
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
