// Package sqlite journals the events in the SQLite database of the service.
package sqlite

import (
	"context"
	"database/sql"
	"fmt"
	"time"

	"go.uber.org/fx"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/event"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
)

// Module provides the EventLog of the database.
var Module = fx.Module("event.sqlite", fx.Provide(New))

type log struct {
	conn database.Conn
	// inTx is set for the repositories of a unit of work.
	inTx bool
}

// New returns the EventLog journaled in db.
func New(db *sql.DB) event.EventLog {
	return &log{conn: db}
}

// NewTx returns the EventLog whose reads and appends belong to tx.
func NewTx(tx *sql.Tx) event.EventLog {
	return &log{conn: tx, inTx: true}
}

// Append reads the last sequence of the user and writes the next one in one statement, which
// SQLite runs under its single write lock: two appends never read the same last sequence.
func (l *log) Append(ctx context.Context, userID string, e *hubloov1.Event) (int64, error) {
	if err := l.outside(ctx); err != nil {
		return 0, err
	}
	if e.GetTime() == nil {
		e.Time = timestamppb.New(time.Now())
	}
	payload := proto.CloneOf(e)
	payload.Seq, payload.Time = 0, nil
	encoded, err := proto.Marshal(payload)
	if err != nil {
		return 0, fmt.Errorf("encode the event: %w", err)
	}
	if encoded == nil {
		encoded = []byte{}
	}
	var seq int64
	err = l.conn.QueryRowContext(ctx, `INSERT INTO events (user_id, seq, session_id, time, payload)
		SELECT ?, COALESCE(MAX(seq), 0) + 1, ?, ?, ? FROM events WHERE user_id = ?
		RETURNING seq`,
		userID, nullable(event.SessionID(e)), e.GetTime().AsTime().UnixNano(), encoded, userID).Scan(&seq)
	if database.IsForeignKeyViolation(err) {
		return 0, fmt.Errorf("user %s: %w", userID, user.ErrNotFound)
	}
	if err != nil {
		return 0, fmt.Errorf("journal the event: %w", err)
	}
	e.Seq = seq
	return seq, nil
}

func (l *log) After(ctx context.Context, userID string, after int64, limit int) ([]*hubloov1.Event, error) {
	if err := l.outside(ctx); err != nil {
		return nil, err
	}
	if limit <= 0 {
		limit = event.DefaultLimit
	}
	rows, err := l.conn.QueryContext(ctx,
		"SELECT seq, time, payload FROM events WHERE user_id = ? AND seq > ? ORDER BY seq LIMIT ?",
		userID, after, limit)
	if err != nil {
		return nil, fmt.Errorf("read the events: %w", err)
	}
	defer func() { _ = rows.Close() }()
	var events []*hubloov1.Event
	for rows.Next() {
		var (
			seq, at int64
			payload []byte
		)
		if err := rows.Scan(&seq, &at, &payload); err != nil {
			return nil, fmt.Errorf("read an event: %w", err)
		}
		e := &hubloov1.Event{}
		if err := proto.Unmarshal(payload, e); err != nil {
			return nil, fmt.Errorf("decode the event %d: %w", seq, err)
		}
		e.Seq = seq
		e.Time = timestamppb.New(time.Unix(0, at))
		events = append(events, e)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("read the events: %w", err)
	}
	return events, nil
}

func (l *log) Erase(ctx context.Context, userID, sessionID string) error {
	if err := l.outside(ctx); err != nil {
		return err
	}
	encoded, err := proto.Marshal(event.Deleted(sessionID))
	if err != nil {
		return fmt.Errorf("encode the event: %w", err)
	}
	if _, err := l.conn.ExecContext(ctx, "UPDATE events SET payload = ? WHERE user_id = ? AND session_id = ?",
		encoded, userID, sessionID); err != nil {
		return fmt.Errorf("erase the events of the session: %w", err)
	}
	return nil
}

func (l *log) Cursor(ctx context.Context, userID string) (int64, error) {
	if err := l.outside(ctx); err != nil {
		return 0, err
	}
	var seq int64
	if err := l.conn.QueryRowContext(ctx, "SELECT COALESCE(MAX(seq), 0) FROM events WHERE user_id = ?",
		userID).Scan(&seq); err != nil {
		return 0, fmt.Errorf("read the cursor: %w", err)
	}
	return seq, nil
}

func nullable(s string) sql.NullString {
	return sql.NullString{String: s, Valid: s != ""}
}

// outside refuses, with store.ErrNested, the ctx of a unit of work given to the repository outside
// it: its statements would wait for the transaction of the unit of work, which waits for them.
func (l *log) outside(ctx context.Context) error {
	if l.inTx {
		return nil
	}
	return store.Outside(ctx)
}
