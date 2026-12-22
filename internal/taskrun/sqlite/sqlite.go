// Package sqlite stores the executions of the tasks and their messages in the SQLite database of the
// service.
package sqlite

import (
	"context"
	"errors"
	"fmt"
	"time"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

type repository struct {
	conn database.Conn
}

// New returns the Repository stored through conn: the transaction of a unit of work.
func New(conn database.Conn) taskrun.Repository {
	return &repository{conn: conn}
}

// at is a time as it is stored.
func at(nanoseconds int64) time.Time { return time.Unix(0, nanoseconds).UTC() }

// rows reads the rows of a statement, each through scan.
func (r *repository) rows(ctx context.Context, what, statement string, args []any, scan func(row func(dest ...any) error) error) error {
	found, err := r.conn.QueryContext(ctx, statement, args...)
	if err != nil {
		return fmt.Errorf("read %s: %w", what, err)
	}
	defer func() { _ = found.Close() }()
	for found.Next() {
		if err := scan(found.Scan); err != nil {
			return fmt.Errorf("read %s: %w", what, err)
		}
	}
	if err := found.Err(); err != nil {
		return fmt.Errorf("read %s: %w", what, err)
	}
	return nil
}

// change runs a statement that must touch a row, or fails with missing.
func (r *repository) change(ctx context.Context, what string, missing error, statement string, args ...any) error {
	result, err := r.conn.ExecContext(ctx, statement, args...)
	if err != nil {
		return fmt.Errorf("%s: %w", what, err)
	}
	touched, err := result.RowsAffected()
	if err != nil {
		return fmt.Errorf("%s: %w", what, err)
	}
	if touched == 0 {
		return missing
	}
	return nil
}

func (r *repository) Create(ctx context.Context, userID string, e *taskrun.Execution) error {
	executionID, err := id.New("exe")
	if err != nil {
		return err //nolint:wrapcheck // already says what failed
	}
	created := time.Now().UTC()
	err = r.change(ctx, "create an execution", task.ErrNotFound, `INSERT INTO task_executions
			(id, user_id, task_id, mode, state, session_id, briefed, blocked, archived, created_at)
		SELECT ?, user_id, id, ?, ?, '', 0, 0, 0, ? FROM tasks WHERE id = ? AND user_id = ?`,
		executionID, e.Mode, e.State, created.UnixNano(), e.TaskID, userID)
	if database.IsUniqueViolation(err) {
		return taskrun.ErrRunning
	}
	if err != nil {
		return err
	}
	e.ID, e.CreateTime = executionID, created
	return r.Save(ctx, userID, e)
}

func (r *repository) OfTask(ctx context.Context, userID, taskID string) ([]*taskrun.Execution, error) {
	return r.executions(ctx, "e.user_id = ? AND e.task_id = ? ORDER BY e.created_at DESC, e.id DESC", userID, taskID)
}

func (r *repository) OfSession(ctx context.Context, userID, sessionID string) (*taskrun.Execution, error) {
	if sessionID == "" {
		return nil, taskrun.ErrNotFound
	}
	found, err := r.executions(ctx, `e.user_id = ?1 AND (e.session_id = ?2
			OR e.id IN (SELECT execution_id FROM task_execution_subtasks WHERE session_id = ?2)
			OR e.id IN (SELECT execution_id FROM task_execution_reviews WHERE session_id = ?2))
		ORDER BY e.created_at DESC, e.id DESC LIMIT 1`, userID, sessionID)
	if err != nil {
		return nil, err
	}
	if len(found) == 0 {
		return nil, taskrun.ErrNotFound
	}
	return found[0], nil
}

func (r *repository) Open(ctx context.Context, userID string) ([]*taskrun.Execution, error) {
	return r.executions(ctx, "e.user_id = ? AND e.state <> ? ORDER BY e.created_at, e.id",
		userID, hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_ENDED)
}

func (r *repository) Unarchived(ctx context.Context, userID string) ([]*taskrun.Execution, error) {
	return r.executions(ctx, `e.user_id = ? AND e.state = ? AND e.archived = 0
			AND (SELECT status FROM tasks WHERE id = e.task_id) = ? ORDER BY e.created_at, e.id`,
		userID, hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_ENDED, hubloov1.TaskStatus_TASK_STATUS_DONE)
}

// executions returns the executions that match where, with everything they hold.
func (r *repository) executions(ctx context.Context, where string, args ...any) ([]*taskrun.Execution, error) {
	var found []*taskrun.Execution
	err := r.rows(ctx, "the executions", `SELECT e.id, e.task_id, e.mode, e.state, e.session_id, e.briefed, e.blocked,
			e.archived, e.created_at FROM task_executions e WHERE `+where, args,
		func(row func(dest ...any) error) error {
			var (
				e       taskrun.Execution
				created int64
			)
			if err := row(&e.ID, &e.TaskID, &e.Mode, &e.State, &e.SessionID, &e.Briefed, &e.Blocked, &e.Archived, &created); err != nil {
				return err
			}
			e.CreateTime = at(created)
			found = append(found, &e)
			return nil
		})
	if err != nil {
		return nil, err
	}
	for _, e := range found {
		if err := r.fill(ctx, e); err != nil {
			return nil, err
		}
	}
	return found, nil
}

// fill reads the sites, the parts and the reviews of an execution.
func (r *repository) fill(ctx context.Context, e *taskrun.Execution) error {
	of := []any{e.ID}
	if err := r.rows(ctx, "the sites of an execution", `SELECT project, folder, provider, name, repository, dir, branch
		FROM task_execution_sites WHERE execution_id = ? ORDER BY position`, of, func(row func(dest ...any) error) error {
		var s taskrun.Site
		if err := row(&s.Project, &s.Folder, &s.Worksite.Provider, &s.Worksite.Name, &s.Worksite.Repository, &s.Worksite.Dir,
			&s.Worksite.Branch); err != nil {
			return err
		}
		e.Sites = append(e.Sites, s)
		return nil
	}); err != nil {
		return err
	}
	if err := r.rows(ctx, "the sub-tasks of an execution", `SELECT task_id, state, session_id, note, told, blocked
		FROM task_execution_subtasks WHERE execution_id = ? ORDER BY position`, of, func(row func(dest ...any) error) error {
		var p taskrun.Part
		if err := row(&p.TaskID, &p.State, &p.SessionID, &p.Note, &p.Told, &p.Blocked); err != nil {
			return err
		}
		e.Parts = append(e.Parts, &p)
		return nil
	}); err != nil {
		return err
	}
	return r.rows(ctx, "the reviews of an execution", `SELECT url, repository, session_id, state, merged, blocked
		FROM task_execution_reviews WHERE execution_id = ? ORDER BY position`, of, func(row func(dest ...any) error) error {
		var one taskrun.Review
		if err := row(&one.URL, &one.Repository, &one.SessionID, &one.State, &one.Merged, &one.Blocked); err != nil {
			return err
		}
		e.Reviews = append(e.Reviews, &one)
		return nil
	})
}

func (r *repository) Latest(ctx context.Context, userID, spaceID string) (map[string]*hubloov1.TaskExecution, error) {
	latest := map[string]*hubloov1.TaskExecution{}
	err := r.rows(ctx, "the latest executions", `SELECT e.task_id, e.mode, e.state, e.session_id
		FROM task_executions e JOIN tasks t ON t.id = e.task_id
		WHERE e.user_id = ? AND t.space_id = ? ORDER BY e.created_at, e.id`, []any{userID, spaceID},
		func(row func(dest ...any) error) error {
			var (
				taskID string
				shown  hubloov1.TaskExecution
			)
			if err := row(&taskID, &shown.Mode, &shown.State, &shown.SessionId); err != nil {
				return err
			}
			latest[taskID] = &shown
			return nil
		})
	return latest, err
}

func (r *repository) Save(ctx context.Context, userID string, e *taskrun.Execution) error {
	return database.InTx(ctx, r.conn, func(tx database.Conn) error { //nolint:wrapcheck // says what failed
		in := &repository{conn: tx}
		if err := in.change(ctx, "save an execution", taskrun.ErrNotFound, `UPDATE task_executions
			SET state = ?, session_id = ?, briefed = ?, blocked = ?, archived = ? WHERE id = ? AND user_id = ?`,
			e.State, e.SessionID, e.Briefed, e.Blocked, e.Archived, e.ID, userID); err != nil {
			return err
		}
		return in.saveHeld(ctx, e)
	})
}

// saveHeld writes the sites, the parts and the reviews of an execution in place of those before.
func (r *repository) saveHeld(ctx context.Context, e *taskrun.Execution) error {
	for _, table := range []string{"task_execution_sites", "task_execution_subtasks", "task_execution_reviews"} {
		if _, err := r.conn.ExecContext(ctx, "DELETE FROM "+table+" WHERE execution_id = ?", e.ID); err != nil { //nolint:gosec // the table is a constant of this function
			return fmt.Errorf("save what an execution holds: %w", err)
		}
	}
	for position, s := range e.Sites {
		if _, err := r.conn.ExecContext(ctx, `INSERT INTO task_execution_sites
			(execution_id, position, project, folder, provider, name, repository, dir, branch) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
			e.ID, position, s.Project, s.Folder, s.Worksite.Provider, s.Worksite.Name, s.Worksite.Repository, s.Worksite.Dir,
			s.Worksite.Branch); err != nil {
			return fmt.Errorf("save the sites of an execution: %w", err)
		}
	}
	for position, p := range e.Parts {
		if _, err := r.conn.ExecContext(ctx, `INSERT INTO task_execution_subtasks
				(execution_id, task_id, position, state, session_id, note, told, blocked)
			SELECT ?, id, ?, ?, ?, ?, ?, ? FROM tasks WHERE id = ?`,
			e.ID, position, p.State, p.SessionID, p.Note, p.Told, p.Blocked, p.TaskID); err != nil {
			return fmt.Errorf("save the sub-tasks of an execution: %w", err)
		}
	}
	for position, one := range e.Reviews {
		if _, err := r.conn.ExecContext(ctx, `INSERT INTO task_execution_reviews
			(execution_id, position, url, repository, session_id, state, merged, blocked) VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
			e.ID, position, one.URL, one.Repository, one.SessionID, one.State, one.Merged, one.Blocked); err != nil {
			return fmt.Errorf("save the reviews of an execution: %w", err)
		}
	}
	return nil
}

func (r *repository) Delete(ctx context.Context, userID, executionID string) error {
	return r.change(ctx, "delete an execution", taskrun.ErrNotFound,
		"DELETE FROM task_executions WHERE id = ? AND user_id = ?", executionID, userID)
}

func (r *repository) AddMessage(ctx context.Context, userID string, m *taskrun.Message) error {
	messageID, err := id.New("msg")
	if err != nil {
		return err //nolint:wrapcheck // already says what failed
	}
	created := time.Now().UTC()
	if err := r.change(ctx, "add a message", task.ErrNotFound, `INSERT INTO task_messages
			(id, user_id, task_id, from_session_id, from_name, to_session_id, text, waits, delivered, created_at)
		SELECT ?, user_id, id, ?, ?, ?, ?, ?, ?, ? FROM tasks WHERE id = ? AND user_id = ?`,
		messageID, m.From, m.FromName, m.To, m.Text, m.Waits, m.Delivered, created.UnixNano(), m.TaskID, userID); err != nil {
		return err
	}
	m.ID, m.CreateTime = messageID, created
	return nil
}

func (r *repository) SaveMessage(ctx context.Context, userID string, m taskrun.Message) error {
	err := r.change(ctx, "save a message", taskrun.ErrNotFound,
		"UPDATE task_messages SET waits = ?, delivered = ? WHERE id = ? AND user_id = ?", m.Waits, m.Delivered, m.ID, userID)
	if errors.Is(err, taskrun.ErrNotFound) {
		return nil
	}
	return err
}

func (r *repository) DropMessage(ctx context.Context, userID, messageID string) error {
	if _, err := r.conn.ExecContext(ctx, "DELETE FROM task_messages WHERE id = ? AND user_id = ?", messageID, userID); err != nil {
		return fmt.Errorf("drop a message: %w", err)
	}
	return nil
}

func (r *repository) Messages(ctx context.Context, userID, taskID string) ([]taskrun.Message, error) {
	return r.messages(ctx, "user_id = ? AND task_id = ?", userID, taskID)
}

func (r *repository) Undelivered(ctx context.Context, userID string) ([]taskrun.Message, error) {
	return r.messages(ctx, "user_id = ? AND delivered = 0", userID)
}

func (r *repository) messages(ctx context.Context, where string, args ...any) ([]taskrun.Message, error) {
	var found []taskrun.Message
	err := r.rows(ctx, "the messages of a task", `SELECT id, task_id, from_session_id, from_name, to_session_id, text, waits, delivered,
			created_at FROM task_messages WHERE `+where+` ORDER BY created_at, id`, args,
		func(row func(dest ...any) error) error {
			var (
				m       taskrun.Message
				created int64
			)
			if err := row(&m.ID, &m.TaskID, &m.From, &m.FromName, &m.To, &m.Text, &m.Waits, &m.Delivered, &created); err != nil {
				return err
			}
			m.CreateTime = at(created)
			found = append(found, m)
			return nil
		})
	return found, err
}
