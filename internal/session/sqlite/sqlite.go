// Package sqlite stores the sessions in the SQLite database of the service. The search index of
// their titles follows each write through the triggers of the schema.
package sqlite

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"go.uber.org/fx"
	"google.golang.org/protobuf/encoding/protowire"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Module provides the SessionRepository and the ReadCursorRepository of the database, and purges
// in the background the rows the sessions deleted or cleared hide.
var Module = fx.Module("session.sqlite", fx.Provide(New, NewReadCursors), fx.Invoke(purgeInBackground))

const columns = `id, machine_id, kind, title, state, cwd, settings, archived,
	parent_session_id, pending_permissions, summary, failure, effort_pending, created_at, updated_at, imported,
	forked_from_session_id, archived_automatically, worksite, task_id, task_role, task_start`

// selected adds to the columns whether the session is unread, from the read cursor of its user.
const selected = columns + `,
	EXISTS (SELECT 1 FROM read_cursors c WHERE c.user_id = sessions.user_id
		AND c.session_id = sessions.id AND c.written_seq > c.read_seq)`

type repository struct {
	conn database.Conn
	// inTx is set for the repositories of a unit of work.
	inTx bool
}

// New returns the SessionRepository stored in db.
func New(db *sql.DB) session.SessionRepository {
	return &repository{conn: db}
}

// NewTx returns the SessionRepository whose reads and writes belong to tx.
func NewTx(tx *sql.Tx) session.SessionRepository {
	return &repository{conn: tx, inTx: true}
}

func (r *repository) Create(ctx context.Context, userID string, s *hubloov1.Session) error {
	if err := r.outside(ctx); err != nil {
		return err
	}
	if s.GetId() != "" {
		return session.ErrIDGiven
	}
	sessionID, err := id.New("ses")
	if err != nil {
		return err //nolint:wrapcheck // already says what failed
	}
	now := timestamppb.New(time.Now())
	if s.GetCreateTime() == nil {
		s.CreateTime = now
	}
	if s.GetUpdateTime() == nil {
		s.UpdateTime = s.GetCreateTime()
	}
	if s.GetSettings() == nil {
		s.Settings = &hubloov1.SessionSettings{}
	}
	settings, pending, failure, err := marshal(s)
	if err != nil {
		return err
	}
	worksite, err := marshalWorksite(s)
	if err != nil {
		return err
	}
	err = database.InTx(ctx, r.conn, func(tx database.Conn) error {
		// The foreign key would refuse a parent of another user too, but not say which row is
		// missing.
		if parent := s.GetParentSessionId(); parent != "" {
			var found int
			err := tx.QueryRowContext(ctx, "SELECT 1 FROM sessions WHERE id = ? AND user_id = ? AND deleted = 0", parent, userID).Scan(&found)
			if errors.Is(err, sql.ErrNoRows) {
				return fmt.Errorf("parent session %s: %w", parent, session.ErrNotFound)
			}
			if err != nil {
				return fmt.Errorf("find the parent session: %w", err)
			}
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO sessions (user_id, `+columns+`)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
			userID, sessionID, s.GetMachineId(), s.GetKind(), s.GetTitle(), int32(s.GetState()), s.GetCwd(),
			settings, s.GetArchived(), nullable(s.GetParentSessionId()), pending, s.GetSummary(), failure,
			s.GetEffortPending(), s.GetCreateTime().AsTime().UnixNano(), s.GetUpdateTime().AsTime().UnixNano(),
			s.GetImported(), s.GetForkedFromSessionId(), s.GetArchivedAutomatically(), worksite, s.GetTaskId(), s.GetTaskRole(),
			s.GetTaskStart())
		if database.IsForeignKeyViolation(err) {
			return fmt.Errorf("user %s: %w", userID, user.ErrNotFound)
		}
		if err != nil {
			return fmt.Errorf("create a session: %w", err)
		}
		return nil
	})
	if err != nil {
		return err
	}
	// The identifier is set once stored, so that s can be given again after a failed Create; the
	// unit of work that rolls back a Create puts it back itself (store.Store).
	// A new session has no cursor yet: nothing was written to read.
	s.Id = sessionID
	s.Unread = false
	return nil
}

func (r *repository) Get(ctx context.Context, userID, sessionID string) (*hubloov1.Session, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	return scan(r.conn.QueryRowContext(ctx,
		"SELECT "+selected+" FROM sessions WHERE id = ? AND user_id = ? AND deleted = 0", sessionID, userID).Scan)
}

func (r *repository) GetByExecutorSessionID(ctx context.Context, userID, executorSessionID string) (*hubloov1.Session, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	return scan(r.conn.QueryRowContext(ctx,
		"SELECT "+selected+" FROM sessions WHERE executor_session_id = ? AND user_id = ? AND deleted = 0", executorSessionID, userID).Scan)
}

func (r *repository) List(ctx context.Context, userID string, includeArchived bool) ([]*hubloov1.Session, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	query, args := listQuery(userID, session.Page{IncludeArchived: includeArchived})
	return r.list(ctx, query, args...)
}

func (r *repository) Versions(ctx context.Context, userID string) ([]session.Version, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	rows, err := r.conn.QueryContext(ctx, `SELECT id, updated_at, archived FROM sessions WHERE user_id = ? AND deleted = 0 ORDER BY id`, userID)
	if err != nil {
		return nil, fmt.Errorf("list the versions of the sessions: %w", err)
	}
	defer func() { _ = rows.Close() }()
	var versions []session.Version
	for rows.Next() {
		var (
			v       session.Version
			updated int64
		)
		if err := rows.Scan(&v.ID, &updated, &v.Archived); err != nil {
			return nil, fmt.Errorf("read the version of a session: %w", err)
		}
		v.UpdateTime = time.Unix(0, updated)
		versions = append(versions, v)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("list the versions of the sessions: %w", err)
	}
	return versions, nil
}

func (r *repository) ListPage(ctx context.Context, userID string, page session.Page) ([]*hubloov1.Session, bool, error) {
	if err := r.outside(ctx); err != nil {
		return nil, false, err
	}
	limit := page.Limit
	if limit <= 0 {
		limit = session.DefaultPageLimit
	}
	limit = min(limit, session.MaxPageLimit)
	query, args := listQuery(userID, page)
	// One more row than asked tells whether more follow.
	sessions, err := r.list(ctx, query+" LIMIT ?", append(args, limit+1)...)
	if err != nil {
		return nil, false, err
	}
	if len(sessions) > limit {
		return sessions[:limit], true, nil
	}
	return sessions, false, nil
}

// listQuery returns the query of the sessions of the user in the order of the list, from the
// session after the one page names, and its arguments. Each case is a query of its own, so that it
// reads its rows in order from the index of its case, sessions_by_update or, without the archived
// ones, sessions_by_user, rather than sort every session of the user. The order is total on
// (updated_at, id), so that a page starts exactly after the last session of the previous one.
func listQuery(userID string, page session.Page) (string, []any) {
	query := `SELECT ` + selected + ` FROM sessions WHERE user_id = ? AND deleted = 0`
	args := []any{userID}
	if !page.IncludeArchived {
		query += ` AND archived = 0`
	}
	if page.AfterID != "" {
		query += ` AND (updated_at, id) < (?, ?)`
		args = append(args, page.AfterUpdateTime.UnixNano(), page.AfterID)
	}
	return query + ` ORDER BY updated_at DESC, id DESC`, args
}

// list reads the sessions a query of listQuery selects.
func (r *repository) list(ctx context.Context, query string, args ...any) ([]*hubloov1.Session, error) {
	rows, err := r.conn.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("list the sessions: %w", err)
	}
	defer func() { _ = rows.Close() }()
	var sessions []*hubloov1.Session
	for rows.Next() {
		s, err := scan(rows.Scan)
		if err != nil {
			return nil, err
		}
		sessions = append(sessions, s)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("list the sessions: %w", err)
	}
	return sessions, nil
}

func (r *repository) OfTasks(ctx context.Context, userID string, taskIDs []string) ([]session.TaskSession, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	// One argument, however many tasks a space holds.
	among, err := json.Marshal(taskIDs)
	if err != nil {
		return nil, fmt.Errorf("list the sessions of the tasks: %w", err)
	}
	rows, err := r.conn.QueryContext(ctx, `SELECT id, task_id, task_role FROM sessions
		WHERE task_id <> '' AND task_id IN (SELECT value FROM json_each(?)) AND user_id = ? AND deleted = 0
		ORDER BY created_at DESC, id DESC`, string(among), userID)
	if err != nil {
		return nil, fmt.Errorf("list the sessions of the tasks: %w", err)
	}
	defer func() { _ = rows.Close() }()
	var sessions []session.TaskSession
	for rows.Next() {
		var s session.TaskSession
		if err := rows.Scan(&s.ID, &s.TaskID, &s.Role); err != nil {
			return nil, fmt.Errorf("read a session of a task: %w", err)
		}
		sessions = append(sessions, s)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("list the sessions of the tasks: %w", err)
	}
	return sessions, nil
}

func (r *repository) Update(ctx context.Context, userID string, s *hubloov1.Session) error {
	return r.UpdateAt(ctx, userID, s, time.Now())
}

func (r *repository) UpdateAt(ctx context.Context, userID string, s *hubloov1.Session, at time.Time) error {
	if err := r.outside(ctx); err != nil {
		return err
	}
	settings, pending, failure, err := marshal(s)
	if err != nil {
		return err
	}
	worksite, err := marshalWorksite(s)
	if err != nil {
		return err
	}
	updated := timestamppb.New(at)
	result, err := r.conn.ExecContext(ctx, `UPDATE sessions SET title = ?, state = ?, cwd = ?,
		settings = ?, archived = ?, archived_automatically = ?, pending_permissions = ?, summary = ?, failure = ?,
		effort_pending = ?, forked_from_session_id = ?, worksite = ?, task_id = ?, task_role = ?, task_start = ?,
		updated_at = ?
		WHERE id = ? AND user_id = ? AND deleted = 0`,
		s.GetTitle(), int32(s.GetState()), s.GetCwd(), settings, s.GetArchived(), s.GetArchivedAutomatically(),
		pending, s.GetSummary(), failure, s.GetEffortPending(), s.GetForkedFromSessionId(), worksite,
		s.GetTaskId(), s.GetTaskRole(), s.GetTaskStart(), updated.AsTime().UnixNano(), s.GetId(), userID)
	if err := affected(result, err, "update the session"); err != nil {
		return err
	}
	s.UpdateTime = updated
	return nil
}

// tree selects the identifiers of a session and of its sub-agents at any depth, given the session
// and the user three times. A deleted session, sub-agent or not, is gone already: it is no part of
// a tree.
const tree = `WITH RECURSIVE tree (id) AS (
		SELECT id FROM sessions WHERE id = ? AND user_id = ? AND deleted = 0
		UNION SELECT s.id FROM sessions s JOIN tree ON s.parent_session_id = tree.id AND s.user_id = ?
			AND s.deleted = 0
	)`

// Delete marks the session and its sub-agents deleted, which hides them and their events, empties
// their rows of everything of the user but their items, touched paths and events, and leaves those
// to the purge: removing thousands of rows from the search indexes, or rewriting thousands of
// events, takes seconds, too long to hold the write lock.
func (r *repository) Delete(ctx context.Context, userID, sessionID string) ([]string, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	var deleted []string
	err := database.InTx(ctx, r.conn, func(tx database.Conn) error {
		if _, err := tx.ExecContext(ctx, tree+`INSERT INTO deleted_conversations (user_id, executor_session_id, deleted_at)
			SELECT user_id, executor_session_id, ? FROM sessions
			WHERE user_id = ? AND id IN (SELECT id FROM tree) AND executor_session_id IS NOT NULL
			ON CONFLICT DO NOTHING`,
			sessionID, userID, userID, time.Now().UnixNano(), userID); err != nil {
			return fmt.Errorf("remember the deleted conversations: %w", err)
		}
		for _, table := range []string{"read_cursors", "history_imports", "session_paths_pending"} {
			if _, err := tx.ExecContext(ctx, tree+`DELETE FROM `+table+` WHERE user_id = ? AND session_id IN (SELECT id FROM tree)`,
				sessionID, userID, userID, userID); err != nil {
				return fmt.Errorf("delete the %s of the session: %w", table, err)
			}
		}
		// The title leaves the search index through its trigger.
		rows, err := tx.QueryContext(ctx, tree+`UPDATE sessions SET deleted = 1, purge = 1, title = '', cwd = '',
			settings = x'', pending_permissions = NULL, summary = '', failure = NULL, effort_pending = 0,
			executor_session_id = NULL, forked_from_session_id = '', worksite = NULL, task_id = '', task_role = 0,
			task_start = 0
			WHERE user_id = ? AND id IN (SELECT id FROM tree)
			RETURNING id`, sessionID, userID, userID, userID)
		if err != nil {
			return fmt.Errorf("delete the session: %w", err)
		}
		defer func() { _ = rows.Close() }()
		for rows.Next() {
			var id string
			if err := rows.Scan(&id); err != nil {
				return fmt.Errorf("delete the session: %w", err)
			}
			deleted = append(deleted, id)
		}
		if err := rows.Err(); err != nil {
			return fmt.Errorf("delete the session: %w", err)
		}
		if len(deleted) == 0 {
			return session.ErrNotFound
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return deleted, nil
}

func (r *repository) ConversationDeleted(ctx context.Context, userID, executorSessionID string) (bool, error) {
	if err := r.outside(ctx); err != nil {
		return false, err
	}
	var found int
	err := r.conn.QueryRowContext(ctx,
		"SELECT 1 FROM deleted_conversations WHERE user_id = ? AND executor_session_id = ?",
		userID, executorSessionID).Scan(&found)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("look up a deleted conversation: %w", err)
	}
	return true, nil
}

// heldByOthers is the query of ConversationHeldByOthers, given the user and the identifier twice.
// It walks the users rather than the sessions, each CROSS JOIN keeping them in its outer loop: the
// identifier of the executor leads no index, and every index of the sessions and of the deleted
// conversations starts with their user.
const heldByOthers = `SELECT
	EXISTS (SELECT 1 FROM users u CROSS JOIN sessions s ON s.user_id = u.id
		WHERE u.id <> ? AND s.executor_session_id = ? AND s.deleted = 0)
	OR EXISTS (SELECT 1 FROM users u CROSS JOIN deleted_conversations d ON d.user_id = u.id
		WHERE u.id <> ? AND d.executor_session_id = ?)`

func (r *repository) ConversationHeldByOthers(ctx context.Context, userID, executorSessionID string) (bool, error) {
	if err := r.outside(ctx); err != nil {
		return false, err
	}
	var held bool
	err := r.conn.QueryRowContext(ctx, heldByOthers, userID, executorSessionID, userID, executorSessionID).Scan(&held)
	if err != nil {
		return false, fmt.Errorf("look up the conversations of the other users: %w", err)
	}
	return held, nil
}

func (r *repository) SetExecutorSessionID(ctx context.Context, userID, sessionID, executorSessionID string) error {
	return r.recordExecutorSession(ctx, userID, sessionID, executorSessionID, true)
}

func (r *repository) ClaimExecutorSessionID(ctx context.Context, userID, sessionID, executorSessionID string) error {
	return r.recordExecutorSession(ctx, userID, sessionID, executorSessionID, false)
}

// recordExecutorSession records the identifier of the session of the agent, and whether the agent
// started it.
func (r *repository) recordExecutorSession(ctx context.Context, userID, sessionID, executorSessionID string, started bool) error {
	if err := r.outside(ctx); err != nil {
		return err
	}
	return database.InTx(ctx, r.conn, func(tx database.Conn) error {
		// A session that takes up another identifier drops the conversation of the one it had, as
		// when a rewind to its first message starts its agent afresh: the conversation is
		// remembered as deleted, so that the import never brings it back.
		if executorSessionID != "" {
			if _, err := tx.ExecContext(ctx, `INSERT INTO deleted_conversations (user_id, executor_session_id, deleted_at)
				SELECT user_id, executor_session_id, ? FROM sessions
				WHERE id = ? AND user_id = ? AND deleted = 0 AND executor_session_id IS NOT NULL AND executor_session_id <> ?
				ON CONFLICT DO NOTHING`,
				time.Now().UnixNano(), sessionID, userID, executorSessionID); err != nil {
				return fmt.Errorf("remember the conversation given up: %w", err)
			}
		}
		result, err := tx.ExecContext(ctx,
			"UPDATE sessions SET executor_session_id = ?, executor_session_started = ? WHERE id = ? AND user_id = ? AND deleted = 0",
			nullable(executorSessionID), started, sessionID, userID)
		if database.IsUniqueViolation(err) {
			return fmt.Errorf("executor session %s: %w", executorSessionID, session.ErrExists)
		}
		return affected(result, err, "record the executor session")
	})
}

func (r *repository) ExecutorSessionID(ctx context.Context, userID, sessionID string) (string, bool, error) {
	if err := r.outside(ctx); err != nil {
		return "", false, err
	}
	var (
		executorSessionID sql.NullString
		started           bool
	)
	err := r.conn.QueryRowContext(ctx,
		"SELECT executor_session_id, executor_session_started FROM sessions WHERE id = ? AND user_id = ? AND deleted = 0",
		sessionID, userID).Scan(&executorSessionID, &started)
	if errors.Is(err, sql.ErrNoRows) {
		return "", false, session.ErrNotFound
	}
	if err != nil {
		return "", false, fmt.Errorf("read the executor session: %w", err)
	}
	return executorSessionID.String, executorSessionID.Valid && started, nil
}

// affected turns an update that matched no row into ErrNotFound.
func affected(result sql.Result, err error, doing string) error {
	if err != nil {
		return fmt.Errorf("%s: %w", doing, err)
	}
	n, err := result.RowsAffected()
	if err != nil {
		return fmt.Errorf("%s: %w", doing, err)
	}
	if n == 0 {
		return session.ErrNotFound
	}
	return nil
}

// marshal encodes the messages of a session: its settings, and its pending permission and failure,
// nil when it has none.
func marshal(s *hubloov1.Session) (settings, pending, failure []byte, err error) {
	settings, err = proto.Marshal(s.GetSettings())
	if err != nil {
		return nil, nil, nil, fmt.Errorf("encode the settings: %w", err)
	}
	if settings == nil {
		settings = []byte{}
	}
	// Each request is prefixed by its length, so an empty request still takes a byte and an empty
	// list stays NULL.
	for _, request := range s.GetPendingPermissions() {
		encoded, err := proto.Marshal(request)
		if err != nil {
			return nil, nil, nil, fmt.Errorf("encode a pending permission: %w", err)
		}
		pending = protowire.AppendBytes(pending, encoded)
	}
	if s.GetFailure() != nil {
		if failure, err = proto.Marshal(s.GetFailure()); err != nil {
			return nil, nil, nil, fmt.Errorf("encode the failure: %w", err)
		}
	}
	return settings, pending, failure, nil
}

// marshalWorksite encodes the worksite of a session; nil, stored NULL, when it has none.
func marshalWorksite(s *hubloov1.Session) ([]byte, error) {
	if s.GetWorksite() == nil {
		return nil, nil
	}
	worksite, err := proto.Marshal(s.GetWorksite())
	if err != nil {
		return nil, fmt.Errorf("encode the worksite: %w", err)
	}
	// A worksite with every field empty is still one: it stores as an empty value, not NULL.
	if worksite == nil {
		worksite = []byte{}
	}
	return worksite, nil
}

func unmarshalPending(data []byte) ([]*hubloov1.PermissionRequest, error) {
	var requests []*hubloov1.PermissionRequest
	for len(data) > 0 {
		encoded, n := protowire.ConsumeBytes(data)
		if n < 0 {
			return nil, fmt.Errorf("decode the pending permissions: %w", protowire.ParseError(n))
		}
		request := &hubloov1.PermissionRequest{}
		if err := proto.Unmarshal(encoded, request); err != nil {
			return nil, fmt.Errorf("decode the pending permissions: %w", err)
		}
		requests = append(requests, request)
		data = data[n:]
	}
	return requests, nil
}

func nullable(s string) sql.NullString {
	return sql.NullString{String: s, Valid: s != ""}
}

// scan reads a row through the Scan of a *sql.Row or a *sql.Rows.
func scan(row func(dest ...any) error) (*hubloov1.Session, error) {
	var (
		s                    hubloov1.Session
		state                int32
		settings, pending    []byte
		failure, worksite    []byte
		parent               sql.NullString
		created, lastUpdated int64
	)
	err := row(&s.Id, &s.MachineId, &s.Kind, &s.Title, &state, &s.Cwd, &settings, &s.Archived,
		&parent, &pending, &s.Summary, &failure, &s.EffortPending, &created, &lastUpdated, &s.Imported,
		&s.ForkedFromSessionId, &s.ArchivedAutomatically, &worksite, &s.TaskId, &s.TaskRole, &s.TaskStart,
		&s.Unread)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, session.ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("read a session: %w", err)
	}
	s.State = hubloov1.SessionState(state)
	s.ParentSessionId = parent.String
	s.CreateTime = timestamppb.New(time.Unix(0, created))
	s.UpdateTime = timestamppb.New(time.Unix(0, lastUpdated))
	s.Settings = &hubloov1.SessionSettings{}
	if err := proto.Unmarshal(settings, s.Settings); err != nil {
		return nil, fmt.Errorf("decode the settings: %w", err)
	}
	if s.PendingPermissions, err = unmarshalPending(pending); err != nil {
		return nil, err
	}
	if len(failure) > 0 {
		s.Failure = &hubloov1.SessionFailure{}
		if err := proto.Unmarshal(failure, s.Failure); err != nil {
			return nil, fmt.Errorf("decode the failure: %w", err)
		}
	}
	if worksite != nil {
		s.Worksite = &hubloov1.Worksite{}
		if err := proto.Unmarshal(worksite, s.Worksite); err != nil {
			return nil, fmt.Errorf("decode the worksite: %w", err)
		}
	}
	return &s, nil
}

// outside refuses, with store.ErrNested, the ctx of a unit of work given to the repository outside
// it: its statements would wait for the transaction of the unit of work, which waits for them.
func (r *repository) outside(ctx context.Context) error {
	if r.inTx {
		return nil
	}
	return store.Outside(ctx)
}
