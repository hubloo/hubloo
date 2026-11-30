// Package sqlite stores the items of the sessions in the SQLite database of the service. The
// search index of their text follows each write through the triggers of the schema.
package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"slices"
	"time"

	"go.uber.org/fx"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Module provides the ItemRepository of the database.
var Module = fx.Module("item.sqlite", fx.Provide(New))

type repository struct {
	db *sql.DB
}

// New returns the ItemRepository stored in db.
func New(db *sql.DB) item.ItemRepository {
	return &repository{db: db}
}

// Upsert reads the item and writes it in one transaction, whose write lock keeps two items of a
// session from taking the same position.
func (r *repository) Upsert(ctx context.Context, userID string, it *hubloov1.Item) error {
	if it.GetId() == "" {
		itemID, err := id.New("itm")
		if err != nil {
			return err //nolint:wrapcheck // already says what failed
		}
		it.Id = itemID
	}
	content, err := marshal(it)
	if err != nil {
		return err
	}
	text := item.SearchText(it)
	now := time.Now().UnixNano()
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin: %w", err)
	}
	defer func() { _ = tx.Rollback() }()
	var (
		sessionID string
		position  int64
		created   int64
	)
	err = tx.QueryRowContext(ctx, "SELECT session_id, position, created_at FROM items WHERE id = ? AND user_id = ?",
		it.GetId(), userID).Scan(&sessionID, &position, &created)
	switch {
	case err == nil:
		if sessionID != it.GetSessionId() {
			return fmt.Errorf("item %s: %w", it.GetId(), item.ErrNotFound)
		}
		if _, err := tx.ExecContext(ctx, "UPDATE items SET content = ?, text = ?, updated_at = ? WHERE id = ? AND user_id = ?",
			content, text, now, it.GetId(), userID); err != nil {
			return fmt.Errorf("update the item: %w", err)
		}
	case errors.Is(err, sql.ErrNoRows):
		created = now
		if it.GetCreateTime() != nil {
			created = it.GetCreateTime().AsTime().UnixNano()
		}
		position, err = insert(ctx, tx, userID, it, content, text, created, now)
		if err != nil {
			return err
		}
	default:
		return fmt.Errorf("find the item: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("store the item: %w", err)
	}
	it.Position = position
	it.CreateTime = timestamppb.New(time.Unix(0, created))
	return nil
}

// insert adds an item after the last one of its session, which it reads through the session of
// the user: no row comes out when the session is not the user's.
func insert(ctx context.Context, tx *sql.Tx, userID string, it *hubloov1.Item, content []byte, text string, created, now int64) (int64, error) {
	var position int64
	err := tx.QueryRowContext(ctx, `INSERT INTO items
		(id, session_id, user_id, position, content, text, created_at, updated_at)
		SELECT ?, s.id, s.user_id,
			COALESCE((SELECT MAX(position) FROM items WHERE session_id = s.id), 0) + 1, ?, ?, ?, ?
		FROM sessions s WHERE s.id = ? AND s.user_id = ?
		RETURNING position`,
		it.GetId(), content, text, created, now, it.GetSessionId(), userID).Scan(&position)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return 0, fmt.Errorf("session %s: %w", it.GetSessionId(), session.ErrNotFound)
	case database.IsUniqueViolation(err):
		// The identifier is taken by an item of another user.
		return 0, fmt.Errorf("item %s: %w", it.GetId(), item.ErrNotFound)
	case err != nil:
		return 0, fmt.Errorf("add the item: %w", err)
	}
	return position, nil
}

func (r *repository) Get(ctx context.Context, userID, itemID string) (*hubloov1.Item, error) {
	found, err := scan(r.db.QueryRowContext(ctx,
		"SELECT id, session_id, position, content, created_at FROM items WHERE id = ? AND user_id = ?",
		itemID, userID).Scan)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, item.ErrNotFound
	}
	return found, err
}

func (r *repository) ListPage(ctx context.Context, userID, sessionID string, before int64, limit int) ([]*hubloov1.Item, bool, error) {
	if limit <= 0 {
		limit = item.DefaultPageLimit
	}
	limit = min(limit, item.MaxPageLimit)
	var found int
	err := r.db.QueryRowContext(ctx, "SELECT 1 FROM sessions WHERE id = ? AND user_id = ?", sessionID, userID).Scan(&found)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, false, session.ErrNotFound
	}
	if err != nil {
		return nil, false, fmt.Errorf("find the session: %w", err)
	}
	// One more row than asked tells whether older items remain.
	rows, err := r.db.QueryContext(ctx, `SELECT id, session_id, position, content, created_at FROM items
		WHERE session_id = ? AND user_id = ? AND (? = 0 OR position < ?)
		ORDER BY position DESC LIMIT ?`,
		sessionID, userID, before, before, limit+1)
	if err != nil {
		return nil, false, fmt.Errorf("list the items: %w", err)
	}
	defer func() { _ = rows.Close() }()
	items := make([]*hubloov1.Item, 0, limit)
	for rows.Next() {
		it, err := scan(rows.Scan)
		if err != nil {
			return nil, false, err
		}
		items = append(items, it)
	}
	if err := rows.Err(); err != nil {
		return nil, false, fmt.Errorf("list the items: %w", err)
	}
	more := len(items) > limit
	if more {
		items = items[:limit]
	}
	slices.Reverse(items)
	return items, more, nil
}

// marshal encodes the item without its identity, which the columns hold.
func marshal(it *hubloov1.Item) ([]byte, error) {
	content := proto.CloneOf(it)
	content.Id, content.SessionId, content.Position, content.CreateTime = "", "", 0, nil
	encoded, err := proto.Marshal(content)
	if err != nil {
		return nil, fmt.Errorf("encode the item: %w", err)
	}
	if encoded == nil {
		encoded = []byte{}
	}
	return encoded, nil
}

// scan reads a row through the Scan of a *sql.Row or a *sql.Rows.
func scan(row func(dest ...any) error) (*hubloov1.Item, error) {
	var (
		itemID, sessionID string
		position, created int64
		content           []byte
	)
	if err := row(&itemID, &sessionID, &position, &content, &created); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, err //nolint:wrapcheck // the callers tell a missing row apart
		}
		return nil, fmt.Errorf("read an item: %w", err)
	}
	it := &hubloov1.Item{}
	if err := proto.Unmarshal(content, it); err != nil {
		return nil, fmt.Errorf("decode the item: %w", err)
	}
	it.Id, it.SessionId, it.Position = itemID, sessionID, position
	it.CreateTime = timestamppb.New(time.Unix(0, created))
	return it, nil
}
