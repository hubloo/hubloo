package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
)

type cursors struct {
	conn database.Conn
	// inTx is set for the repositories of a unit of work.
	inTx bool
}

// NewReadCursors returns the ReadCursorRepository stored in db.
func NewReadCursors(db *sql.DB) session.ReadCursorRepository {
	return &cursors{conn: db}
}

// NewReadCursorsTx returns the ReadCursorRepository whose reads and writes belong to tx.
func NewReadCursorsTx(tx *sql.Tx) session.ReadCursorRepository {
	return &cursors{conn: tx, inTx: true}
}

func (c *cursors) Wrote(ctx context.Context, userID, sessionID string, seq int64) error {
	return c.advance(ctx, userID, sessionID, 0, seq, "written_seq")
}

func (c *cursors) Read(ctx context.Context, userID, sessionID string, seq int64) error {
	return c.advance(ctx, userID, sessionID, seq, 0, "read_seq")
}

// advance creates the cursor of the session, read through the session of the user so that no
// cursor is ever made for a session of another user, then raises column to the new seq.
func (c *cursors) advance(ctx context.Context, userID, sessionID string, read, written int64, column string) error {
	if err := c.outside(ctx); err != nil {
		return err
	}
	var seq int64
	err := c.conn.QueryRowContext(ctx, `INSERT INTO read_cursors (user_id, session_id, read_seq, written_seq)
		SELECT s.user_id, s.id, ?, ? FROM sessions s WHERE s.id = ? AND s.user_id = ? AND s.deleted = 0
		ON CONFLICT (user_id, session_id) DO UPDATE SET `+column+` = max(`+column+`, excluded.`+column+`)
		RETURNING `+column,
		read, written, sessionID, userID).Scan(&seq)
	if errors.Is(err, sql.ErrNoRows) {
		return fmt.Errorf("session %s: %w", sessionID, session.ErrNotFound)
	}
	if err != nil {
		return fmt.Errorf("move the read cursor: %w", err)
	}
	return nil
}

// outside refuses the context of a unit of work in a repository outside it.
func (c *cursors) outside(ctx context.Context) error {
	if c.inTx {
		return nil
	}
	return store.Outside(ctx)
}
