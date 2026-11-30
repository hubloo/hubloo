// Package sqlite keeps the state of the imports of the history in the SQLite database of the
// service.
package sqlite

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"go.uber.org/fx"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
)

// Module provides the ImportRepository of the database.
var Module = fx.Module("history.sqlite", fx.Provide(New))

type repository struct {
	conn database.Conn
	// inTx is set for the repositories of a unit of work.
	inTx bool
}

// New returns the ImportRepository stored in db.
func New(db *sql.DB) history.ImportRepository {
	return &repository{conn: db}
}

// NewTx returns the ImportRepository whose reads and writes belong to tx.
func NewTx(tx *sql.Tx) history.ImportRepository {
	return &repository{conn: tx, inTx: true}
}

func (r *repository) Get(ctx context.Context, userID, sessionID string) (history.ImportState, error) {
	if err := r.outside(ctx); err != nil {
		return history.ImportState{}, err
	}
	var cursor, open string
	state := history.ImportState{SessionID: sessionID}
	err := r.conn.QueryRowContext(ctx,
		"SELECT cursor, open, path, size, title FROM history_imports WHERE session_id = ? AND user_id = ?",
		sessionID, userID).Scan(&cursor, &open, &state.Path, &state.Size, &state.Title)
	if errors.Is(err, sql.ErrNoRows) {
		return history.ImportState{}, history.ErrImportNotFound
	}
	if err != nil {
		return history.ImportState{}, fmt.Errorf("read the import: %w", err)
	}
	if err := json.Unmarshal([]byte(cursor), &state.Cursor); err != nil {
		return history.ImportState{}, fmt.Errorf("decode the cursor of the import: %w", err)
	}
	if err := json.Unmarshal([]byte(open), &state.Open); err != nil {
		return history.ImportState{}, fmt.Errorf("decode the open calls of the import: %w", err)
	}
	return state, nil
}

// Put writes the row of the session for the user: the foreign key refuses a session that does not
// exist for the user, and the conflict on the row of another user's session changes nothing.
func (r *repository) Put(ctx context.Context, userID string, state history.ImportState) error {
	if err := r.outside(ctx); err != nil {
		return err
	}
	cursor, err := json.Marshal(state.Cursor)
	if err != nil {
		return fmt.Errorf("encode the cursor of the import: %w", err)
	}
	open, err := json.Marshal(state.Open)
	if err != nil {
		return fmt.Errorf("encode the open calls of the import: %w", err)
	}
	result, err := r.conn.ExecContext(ctx, `INSERT INTO history_imports
		(session_id, user_id, cursor, open, path, size, title, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT (session_id) DO UPDATE SET cursor = excluded.cursor, open = excluded.open,
			path = excluded.path, size = excluded.size, title = excluded.title, updated_at = excluded.updated_at
		WHERE user_id = excluded.user_id`,
		state.SessionID, userID, string(cursor), string(open), state.Path, state.Size, state.Title, time.Now().UnixNano())
	if database.IsForeignKeyViolation(err) {
		return fmt.Errorf("session %s: %w", state.SessionID, session.ErrNotFound)
	}
	if err != nil {
		return fmt.Errorf("store the import: %w", err)
	}
	if n, err := result.RowsAffected(); err != nil || n == 0 {
		return fmt.Errorf("session %s: %w", state.SessionID, session.ErrNotFound)
	}
	return nil
}

func (r *repository) Delete(ctx context.Context, userID, sessionID string) error {
	if err := r.outside(ctx); err != nil {
		return err
	}
	if _, err := r.conn.ExecContext(ctx, "DELETE FROM history_imports WHERE session_id = ? AND user_id = ?",
		sessionID, userID); err != nil {
		return fmt.Errorf("forget the import: %w", err)
	}
	return nil
}

// outside refuses, with store.ErrNested, the ctx of a unit of work given to the repository outside
// it: its statements would wait for the transaction of the unit of work, which waits for them.
func (r *repository) outside(ctx context.Context) error {
	if r.inTx {
		return nil
	}
	return store.Outside(ctx)
}
