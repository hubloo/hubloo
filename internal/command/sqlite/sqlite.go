// Package sqlite records the commands of the users in the SQLite database of the service.
package sqlite

import (
	"context"
	"database/sql"
	"fmt"
	"time"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/command"
	database "github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
)

// Module provides the CommandLog of the database.
var Module = fx.Module("command.sqlite", fx.Provide(New))

type log struct {
	conn database.Conn
	// inTx is set for the repositories of a unit of work.
	inTx bool
}

// New returns the CommandLog stored in db.
func New(db *sql.DB) command.CommandLog {
	return &log{conn: db}
}

// NewTx returns the CommandLog whose reads and writes belong to tx.
func NewTx(tx *sql.Tx) command.CommandLog {
	return &log{conn: tx, inTx: true}
}

// Record inserts and reads back in one transaction, so that a command recorded meanwhile by
// another call is the one whose result comes back.
func (l *log) Record(ctx context.Context, userID, sessionID, commandID, result string) (bool, string, error) {
	if err := l.outside(ctx); err != nil {
		return false, "", err
	}
	var (
		fresh    bool
		recorded string
	)
	err := database.InTx(ctx, l.conn, func(tx database.Conn) error {
		inserted, err := tx.ExecContext(ctx, `INSERT INTO commands (user_id, session_id, command_id, result, created_at)
			VALUES (?, ?, ?, ?, ?) ON CONFLICT (user_id, session_id, command_id) DO NOTHING`,
			userID, sessionID, commandID, result, time.Now().UnixNano())
		if database.IsForeignKeyViolation(err) {
			return fmt.Errorf("user %s: %w", userID, user.ErrNotFound)
		}
		if err != nil {
			return fmt.Errorf("record the command: %w", err)
		}
		n, err := inserted.RowsAffected()
		if err != nil {
			return fmt.Errorf("record the command: %w", err)
		}
		if n == 1 {
			fresh, recorded = true, result
			return nil
		}
		err = tx.QueryRowContext(ctx, `SELECT result FROM commands
			WHERE user_id = ? AND session_id = ? AND command_id = ?`, userID, sessionID, commandID).Scan(&recorded)
		if err != nil {
			return fmt.Errorf("read the recorded command: %w", err)
		}
		return nil
	})
	if err != nil {
		return false, "", err
	}
	return fresh, recorded, nil
}

func (l *log) Forget(ctx context.Context, userID, sessionID, commandID string) error {
	if err := l.outside(ctx); err != nil {
		return err
	}
	if _, err := l.conn.ExecContext(ctx, `DELETE FROM commands
		WHERE user_id = ? AND session_id = ? AND command_id = ?`, userID, sessionID, commandID); err != nil {
		return fmt.Errorf("forget the command: %w", err)
	}
	return nil
}

func (l *log) Prune(ctx context.Context, userID string, before time.Time) (int64, error) {
	if err := l.outside(ctx); err != nil {
		return 0, err
	}
	result, err := l.conn.ExecContext(ctx, "DELETE FROM commands WHERE user_id = ? AND created_at < ?",
		userID, before.UnixNano())
	if err != nil {
		return 0, fmt.Errorf("prune the commands: %w", err)
	}
	n, err := result.RowsAffected()
	if err != nil {
		return 0, fmt.Errorf("prune the commands: %w", err)
	}
	return n, nil
}

// outside refuses the context of a unit of work in a repository outside it.
func (l *log) outside(ctx context.Context) error {
	if l.inTx {
		return nil
	}
	return store.Outside(ctx)
}
