// Package sqlite stores the items of the sessions in the SQLite database of the service, with the
// files their tool calls touched. The search indexes of their text and of those paths follow each
// write through the triggers of the schema.
package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"slices"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Module provides the ItemRepository of the database, and backfills the touched paths and the
// agents of the items stored before they were kept.
var Module = fx.Module("item.sqlite", fx.Provide(New), fx.Invoke(backfillInBackground))

type repository struct {
	conn database.Conn
	// inTx is set for the repositories of a unit of work.
	inTx bool
	// log tells what the repository failed to do besides what it was asked.
	log zerolog.Logger
}

// New returns the ItemRepository stored in db, which logs to log what it fails to do besides
// what it is asked.
func New(db *sql.DB, log zerolog.Logger) item.ItemRepository {
	return &repository{conn: db, log: log}
}

// NewTx returns the ItemRepository whose reads and writes belong to tx. It logs nothing: the one
// thing the repository logs comes with a page of one agent, which no unit of work reads.
func NewTx(tx *sql.Tx) item.ItemRepository {
	return &repository{conn: tx, inTx: true, log: zerolog.Nop()}
}

// Upsert reads and writes in one transaction, whose write lock keeps two items of a session from
// taking the same position.
func (r *repository) Upsert(ctx context.Context, userID string, it *hubloov1.Item) error {
	if err := r.outside(ctx); err != nil {
		return err
	}
	itemID := it.GetId()
	if itemID == "" {
		generated, err := id.New("itm")
		if err != nil {
			return err //nolint:wrapcheck // already says what failed
		}
		itemID = generated
	}
	content, err := marshal(it)
	if err != nil {
		return err
	}
	row := columns{content: content, text: item.SearchText(it), agentID: it.GetAgentId()}
	touched := item.TouchedPath(it)
	now := time.Now().UnixNano()
	var position, created int64
	err = database.InTx(ctx, r.conn, func(tx database.Conn) error {
		var err error
		if it.GetId() == "" {
			created = now
			if it.GetCreateTime() != nil {
				created = it.GetCreateTime().AsTime().UnixNano()
			}
			position, err = insert(ctx, tx, userID, itemID, it.GetSessionId(), row, created, now)
		} else {
			position, created, err = update(ctx, tx, userID, it, row, now)
		}
		if err != nil {
			return err
		}
		return addPath(ctx, tx, userID, it.GetSessionId(), touched)
	})
	if err != nil {
		return err
	}
	it.Id = itemID
	it.Position = position
	it.CreateTime = timestamppb.New(time.Unix(0, created))
	return nil
}

// columns are what the columns of an item hold besides its identity and times.
type columns struct {
	content []byte
	text    string
	agentID string
}

// insert adds an item after the last one of its session, those cleared included, which it reads
// through the session of the user: no row comes out when the session is not the user's.
func insert(ctx context.Context, tx database.Conn, userID, itemID, sessionID string, row columns, created, now int64) (int64, error) {
	var position int64
	err := tx.QueryRowContext(ctx, `INSERT INTO items
		(id, session_id, user_id, position, content, text, agent_id, created_at, updated_at)
		SELECT ?, s.id, s.user_id,
			max(COALESCE((SELECT MAX(position) FROM items WHERE session_id = s.id), 0), s.items_from - 1) + 1,
			?, ?, ?, ?, ?
		FROM sessions s WHERE s.id = ? AND s.user_id = ? AND s.deleted = 0
		RETURNING position`,
		itemID, row.content, row.text, row.agentID, created, now, sessionID, userID).Scan(&position)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, fmt.Errorf("session %s: %w", sessionID, session.ErrNotFound)
	}
	if err != nil {
		return 0, fmt.Errorf("add the item: %w", err)
	}
	return position, nil
}

// update changes the content of an item of the user in its session and returns its position and
// creation time. An item that is not the user's, or not in that session, does not exist.
func update(ctx context.Context, tx database.Conn, userID string, it *hubloov1.Item, row columns, now int64) (position, created int64, err error) {
	var sessionID string
	err = tx.QueryRowContext(ctx, `SELECT i.session_id, i.position, i.created_at FROM items i
		CROSS JOIN sessions s ON s.id = i.session_id AND s.user_id = i.user_id
		WHERE i.id = ? AND i.user_id = ? AND `+visible,
		it.GetId(), userID).Scan(&sessionID, &position, &created)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && sessionID != it.GetSessionId()) {
		return 0, 0, fmt.Errorf("item %s: %w", it.GetId(), item.ErrNotFound)
	}
	if err != nil {
		return 0, 0, fmt.Errorf("find the item: %w", err)
	}
	if _, err := tx.ExecContext(ctx,
		"UPDATE items SET content = ?, text = ?, agent_id = ?, updated_at = ? WHERE id = ? AND user_id = ?",
		row.content, row.text, row.agentID, now, it.GetId(), userID); err != nil {
		return 0, 0, fmt.Errorf("update the item: %w", err)
	}
	return position, created, nil
}

// kept selects the path a file the agent of a session touched is kept as, given :path, :session
// and :user. A file inside the folder of the session is kept relative to it: the folders above it,
// the same for every path of the user, would otherwise make words such as their user name match
// every path.
const kept = `WITH kept (session_id, user_id, path) AS (
		SELECT s.id, s.user_id, CASE
			WHEN rtrim(s.cwd, '/') <> '' AND length(:path) > length(rtrim(s.cwd, '/')) + 1
				AND substr(:path, 1, length(rtrim(s.cwd, '/')) + 1) = rtrim(s.cwd, '/') || '/'
			THEN substr(:path, length(rtrim(s.cwd, '/')) + 2)
			ELSE :path END
		FROM sessions s WHERE s.id = :session AND s.user_id = :user AND s.deleted = 0)`

// addPath keeps a file the agent of a session touched, once per session. A path cleared before and
// not purged yet shows again, rather than be removed from the search index and added back.
func addPath(ctx context.Context, tx database.Conn, userID, sessionID, path string) error {
	if path == "" {
		return nil
	}
	args := []any{sql.Named("path", path), sql.Named("session", sessionID), sql.Named("user", userID)}
	if _, err := tx.ExecContext(ctx, kept+` INSERT INTO session_paths (session_id, user_id, path)
		SELECT session_id, user_id, path FROM kept WHERE true
		ON CONFLICT (session_id, path) DO NOTHING`, args...); err != nil {
		return fmt.Errorf("keep the path of the item: %w", err)
	}
	if _, err := tx.ExecContext(ctx, kept+` DELETE FROM cleared_paths WHERE rid IN (
		SELECT p.rid FROM kept CROSS JOIN session_paths p ON p.session_id = kept.session_id AND p.path = kept.path)`,
		args...); err != nil {
		return fmt.Errorf("keep the path of the item: %w", err)
	}
	return nil
}

func (r *repository) Get(ctx context.Context, userID, itemID string) (*hubloov1.Item, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	found, err := scan(r.conn.QueryRowContext(ctx, `SELECT i.id, i.session_id, i.position, i.content, i.created_at
		FROM items i CROSS JOIN sessions s ON s.id = i.session_id AND s.user_id = i.user_id
		WHERE i.id = ? AND i.user_id = ? AND `+visible,
		itemID, userID).Scan)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, item.ErrNotFound
	}
	return found, err
}

func (r *repository) ListPage(ctx context.Context, userID, sessionID string, before int64, limit int) ([]*hubloov1.Item, bool, error) {
	return r.listPage(ctx, userID, sessionID, nil, before, limit)
}

func (r *repository) ListAgentPage(ctx context.Context, userID, sessionID, agentID string, before int64, limit int) ([]*hubloov1.Item, bool, error) {
	return r.listPage(ctx, userID, sessionID, &agentID, before, limit)
}

// listPage lists the items of every agent of a session for a nil agent, of that agent otherwise.
func (r *repository) listPage(ctx context.Context, userID, sessionID string, agent *string, before int64, limit int) ([]*hubloov1.Item, bool, error) {
	if err := r.outside(ctx); err != nil {
		return nil, false, err
	}
	if limit <= 0 {
		limit = item.DefaultPageLimit
	}
	limit = min(limit, item.MaxPageLimit)
	var (
		from    int64
		pending sql.NullBool
	)
	err := r.conn.QueryRowContext(ctx, `SELECT s.items_from,
			(SELECT p.read FROM items_agent_pending p WHERE p.session_id = s.id)
		FROM sessions s WHERE s.id = ? AND s.user_id = ? AND s.deleted = 0`,
		sessionID, userID).Scan(&from, &pending)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, false, session.ErrNotFound
	}
	if err != nil {
		return nil, false, fmt.Errorf("find the session: %w", err)
	}
	// One more row than asked tells whether older items remain. The items of a session whose agents
	// the backfill has not kept yet are read whatever their agent, and kept by their content.
	query, args := pageQuery(userID, sessionID, agent, before, from, limit+1)
	unindexed := pending.Valid && agent != nil
	if unindexed {
		query, args = pageQuery(userID, sessionID, nil, before, from, -1)
	}
	if unindexed && !pending.Bool {
		// The backfill takes this session first: its next pages read the index. The page does not
		// need it, and is read without it.
		if _, err := r.conn.ExecContext(ctx, "UPDATE items_agent_pending SET read = 1 WHERE session_id = ? AND user_id = ?",
			sessionID, userID); err != nil {
			r.log.Warn().Err(err).Str("session", sessionID).Msg("hasten the backfill of the agents of the session")
		}
	}
	rows, err := r.conn.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, false, fmt.Errorf("list the items: %w", err)
	}
	defer func() { _ = rows.Close() }()
	items := make([]*hubloov1.Item, 0, limit)
	for len(items) <= limit && rows.Next() {
		it, err := scan(rows.Scan)
		if err != nil {
			return nil, false, err
		}
		if unindexed && it.GetAgentId() != *agent {
			continue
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

// pageQuery selects, newest first, at most rows items (all of them for -1) before a position, from
// position from on: those of every agent for a nil agent, those of agent otherwise, read from
// items_by_agent so a page never skips the items of the others.
func pageQuery(userID, sessionID string, agent *string, before, from int64, rows int) (string, []any) {
	filter, args := "", []any{sessionID, userID}
	if agent != nil {
		filter, args = " AND agent_id = ?", append(args, *agent)
	}
	query := `SELECT id, session_id, position, content, created_at FROM items
		WHERE session_id = ? AND user_id = ?` + filter + ` AND (? = 0 OR position < ?) AND position >= ?
		ORDER BY position DESC LIMIT ?`
	return query, append(args, before, before, from, rows)
}

// Clear hides the items of the session behind the position after them, and its touched paths in
// cleared_paths, and marks the session for the purge, which removes them in the background:
// removing thousands of rows from the search indexes takes seconds, too long to hold the write
// lock. A session of another user has no items to clear but must not look like an empty one.
func (r *repository) Clear(ctx context.Context, userID, sessionID string) error {
	if err := r.outside(ctx); err != nil {
		return err
	}
	return database.InTx(ctx, r.conn, func(tx database.Conn) error {
		result, err := tx.ExecContext(ctx, `UPDATE sessions SET purge = 1, items_from = max(items_from,
			COALESCE((SELECT MAX(position) FROM items WHERE session_id = sessions.id), 0) + 1)
			WHERE id = ? AND user_id = ? AND deleted = 0`, sessionID, userID)
		if err := matched(result, err); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO cleared_paths (rid)
			SELECT rid FROM session_paths WHERE session_id = ? AND user_id = ? ON CONFLICT DO NOTHING`,
			sessionID, userID); err != nil {
			return fmt.Errorf("clear the paths of the session: %w", err)
		}
		// The paths waiting for the backfill go with the items they would come from.
		if _, err := tx.ExecContext(ctx, "DELETE FROM session_paths_pending WHERE session_id = ? AND user_id = ?",
			sessionID, userID); err != nil {
			return fmt.Errorf("clear the pending paths of the session: %w", err)
		}
		return nil
	})
}

// matched turns the clear of a session that matched no row into session.ErrNotFound.
func matched(result sql.Result, err error) error {
	if err != nil {
		return fmt.Errorf("clear the session: %w", err)
	}
	n, err := result.RowsAffected()
	if err != nil {
		return fmt.Errorf("clear the session: %w", err)
	}
	if n == 0 {
		return session.ErrNotFound
	}
	return nil
}

// visible holds for an item i of a session s that every call sees: neither deleted nor cleared.
const visible = `s.deleted = 0 AND i.position >= s.items_from`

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

// outside refuses, with store.ErrNested, the ctx of a unit of work given to the repository outside
// it: its statements would wait for the transaction of the unit of work, which waits for them.
func (r *repository) outside(ctx context.Context) error {
	if r.inTx {
		return nil
	}
	return store.Outside(ctx)
}
