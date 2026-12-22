// Package sqlite stores the spaces and the tasks in the SQLite database of the service.
package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"slices"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

type repository struct {
	conn database.Conn
}

// New returns the Repository stored through conn: the transaction of a unit of work.
func New(conn database.Conn) task.Repository {
	return &repository{conn: conn}
}

func now() int64 { return time.Now().UTC().UnixNano() }

func at(nanoseconds int64) *timestamppb.Timestamp { return timestamppb.New(time.Unix(0, nanoseconds)) }

// query reads the rows of a statement, each through scan.
func query[T any](
	ctx context.Context, conn database.Conn, what, statement string, args []any, scan func(row func(dest ...any) error) (T, error),
) ([]T, error) {
	rows, err := conn.QueryContext(ctx, statement, args...)
	if err != nil {
		return nil, fmt.Errorf("read %s: %w", what, err)
	}
	defer func() { _ = rows.Close() }()
	var read []T
	for rows.Next() {
		one, err := scan(rows.Scan)
		if err != nil {
			return nil, fmt.Errorf("read %s: %w", what, err)
		}
		read = append(read, one)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("read %s: %w", what, err)
	}
	return read, nil
}

// change runs a statement that must touch a row, or fails with missing.
func change(ctx context.Context, conn database.Conn, what string, missing error, statement string, args ...any) error {
	result, err := conn.ExecContext(ctx, statement, args...)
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

func scanID(row func(dest ...any) error) (string, error) {
	var got string
	err := row(&got)
	return got, err
}

func (r *repository) CreateSpace(ctx context.Context, userID, name string) (*hubloov1.Space, error) {
	spaceID, err := id.New("spc")
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	created := now()
	_, err = r.conn.ExecContext(ctx, `INSERT INTO spaces (id, user_id, name, position, created_at, updated_at)
		SELECT ?, ?, ?, COALESCE(MAX(position), 0) + 1, ?, ? FROM spaces WHERE user_id = ?`,
		spaceID, userID, name, created, created, userID)
	if database.IsForeignKeyViolation(err) {
		return nil, fmt.Errorf("user %s: %w", userID, user.ErrNotFound)
	}
	if err != nil {
		return nil, fmt.Errorf("create a space: %w", err)
	}
	return &hubloov1.Space{Id: spaceID, Name: name, CreateTime: at(created), UpdateTime: at(created)}, nil
}

func (r *repository) Spaces(ctx context.Context, userID string) ([]*hubloov1.Space, error) {
	return r.spaces(ctx, "s.user_id = ?", userID)
}

func (r *repository) Space(ctx context.Context, userID, spaceID string) (*hubloov1.Space, error) {
	found, err := r.spaces(ctx, "s.user_id = ? AND s.id = ?", userID, spaceID)
	if err != nil {
		return nil, err
	}
	if len(found) == 0 {
		return nil, task.ErrSpaceNotFound
	}
	return found[0], nil
}

// spaces returns the spaces that match where. A task changes with its sub-tasks at the soonest, so
// the last change of a space is read from all its tasks, its counts from those at the top.
func (r *repository) spaces(ctx context.Context, where string, args ...any) ([]*hubloov1.Space, error) {
	type count struct {
		status         hubloov1.TaskStatus
		tasks, updated int64
	}
	var (
		spaces   []*hubloov1.Space
		statuses = map[string][]hubloov1.TaskStatus{}
		changed  = map[string]int64{}
	)
	_, err := query(ctx, r.conn, "the spaces", `SELECT s.id, s.name, s.created_at, s.updated_at,
			COALESCE(t.status, 0), COUNT(t.id) FILTER (WHERE t.parent_id IS NULL), COALESCE(MAX(t.updated_at), 0)
		FROM spaces s LEFT JOIN tasks t ON t.space_id = s.id
		WHERE `+where+` GROUP BY s.id, t.status ORDER BY s.position, s.id`, args,
		func(row func(dest ...any) error) (struct{}, error) {
			var (
				space            hubloov1.Space
				created, updated int64
				c                count
			)
			if err := row(&space.Id, &space.Name, &created, &updated, &c.status, &c.tasks, &c.updated); err != nil {
				return struct{}{}, err
			}
			if len(spaces) == 0 || spaces[len(spaces)-1].GetId() != space.GetId() {
				space.CreateTime = at(created)
				changed[space.GetId()] = updated
				spaces = append(spaces, &space)
			}
			last := spaces[len(spaces)-1]
			last.TaskCount += int32(c.tasks) //nolint:gosec // a count of tasks written by hand
			if c.status == hubloov1.TaskStatus_TASK_STATUS_DONE {
				last.DoneCount = int32(c.tasks) //nolint:gosec // see above
			}
			if c.tasks > 0 {
				statuses[last.GetId()] = append(statuses[last.GetId()], c.status)
			}
			changed[last.GetId()] = max(changed[last.GetId()], c.updated)
			return struct{}{}, nil
		})
	if err != nil {
		return nil, err
	}
	for _, space := range spaces {
		space.Status = task.SpaceStatus(statuses[space.GetId()])
		space.UpdateTime = at(changed[space.GetId()])
	}
	return spaces, nil
}

func (r *repository) RenameSpace(ctx context.Context, userID, spaceID, name string) error {
	return change(ctx, r.conn, "rename a space", task.ErrSpaceNotFound,
		"UPDATE spaces SET name = ?, updated_at = ? WHERE id = ? AND user_id = ?", name, now(), spaceID, userID)
}

func (r *repository) PlaceSpace(ctx context.Context, userID, spaceID, beforeID string) error {
	return database.InTx(ctx, r.conn, func(tx database.Conn) error { //nolint:wrapcheck // says what failed
		ids, err := query(ctx, tx, "the order of the spaces",
			"SELECT id FROM spaces WHERE user_id = ? ORDER BY position, id", []any{userID}, scanID)
		if err != nil {
			return err
		}
		return place(ctx, tx, "spaces", ids, spaceID, beforeID, task.ErrSpaceNotFound)
	})
}

func (r *repository) DeleteSpace(ctx context.Context, userID, spaceID string) error {
	return change(ctx, r.conn, "delete a space", task.ErrSpaceNotFound,
		"DELETE FROM spaces WHERE id = ? AND user_id = ?", spaceID, userID)
}

// place writes the positions of the rows ids of a table, in their order, with moved right before
// another, or last without one. It fails with missing when ids lacks either.
func place(ctx context.Context, conn database.Conn, table string, ids []string, moved, before string, missing error) error {
	from := slices.Index(ids, moved)
	if from < 0 || moved == before {
		return missing
	}
	ids = slices.Delete(slices.Clone(ids), from, from+1)
	to := len(ids)
	if before != "" {
		if to = slices.Index(ids, before); to < 0 {
			return missing
		}
	}
	for position, rowID := range slices.Insert(ids, to, moved) {
		if _, err := conn.ExecContext(ctx, "UPDATE "+table+" SET position = ? WHERE id = ?", position, rowID); err != nil { //nolint:gosec // the table is a constant of this package
			return fmt.Errorf("order the %s: %w", table, err)
		}
	}
	return nil
}

func (r *repository) Create(ctx context.Context, userID string, t task.NewTask) (*hubloov1.Task, error) {
	taskID, err := id.New("tsk")
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	if _, err := r.Space(ctx, userID, t.SpaceID); err != nil {
		return nil, err
	}
	parent, position := sql.NullString{}, "(SELECT COALESCE(MIN(position), 1) - 1 FROM tasks WHERE space_id = ?1 AND parent_id IS NULL)"
	if t.ParentID != "" {
		above, err := r.Get(ctx, userID, t.ParentID)
		if err != nil {
			return nil, err
		}
		if above.GetSpaceId() != t.SpaceID {
			return nil, task.ErrNotFound
		}
		parent = sql.NullString{String: t.ParentID, Valid: true}
		position = "(SELECT COALESCE(MAX(position), 0) + 1 FROM tasks WHERE parent_id = ?2)"
	}
	created := now()
	if _, err := r.conn.ExecContext(ctx, `INSERT INTO tasks
			(space_id, parent_id, id, user_id, title, description, status, position, created_at, updated_at)
			VALUES (?1, ?2, ?3, ?4, ?5, '', ?6, `+position+`, ?7, ?7)`,
		t.SpaceID, parent, taskID, userID, t.Title, hubloov1.TaskStatus_TASK_STATUS_TODO, created); err != nil {
		return nil, fmt.Errorf("create a task: %w", err)
	}
	return r.Get(ctx, userID, taskID)
}

func (r *repository) Get(ctx context.Context, userID, taskID string) (*hubloov1.Task, error) {
	found, err := r.tasks(ctx, "t.user_id = ? AND t.id = ?", userID, taskID)
	if err != nil {
		return nil, err
	}
	if len(found) == 0 {
		return nil, task.ErrNotFound
	}
	return found[0], nil
}

func (r *repository) List(ctx context.Context, userID, spaceID string) ([]*hubloov1.Task, error) {
	return r.tasks(ctx, "t.user_id = ? AND t.space_id = ?", userID, spaceID)
}

// tasks returns the tasks that match where, with their folders, what they wait for, their criteria,
// the lines of their intention and their pull requests.
func (r *repository) tasks(ctx context.Context, where string, args ...any) ([]*hubloov1.Task, error) {
	tasks, err := query(ctx, r.conn, "the tasks", `SELECT t.id, t.space_id, COALESCE(t.parent_id, ''), t.title, t.description,
			t.status, t.blocked_reason, t.intention <> '', t.created_at, t.updated_at
		FROM tasks t WHERE `+where+` ORDER BY t.position, t.id`, args, scanTask)
	if err != nil {
		return nil, err
	}
	byID := make(map[string]*hubloov1.Task, len(tasks))
	for _, t := range tasks {
		byID[t.GetId()] = t
	}
	join := " JOIN tasks t ON t.id = h.task_id WHERE " + where
	if _, err := query(ctx, r.conn, "the folders of the tasks",
		"SELECT h.task_id, h.name, h.path, h.remote, h.place FROM task_folders h"+join+" ORDER BY h.task_id, h.position", args,
		func(row func(dest ...any) error) (struct{}, error) {
			var (
				taskID string
				f      hubloov1.TaskFolder
			)
			if err := row(&taskID, &f.Name, &f.Path, &f.Remote, &f.Place); err != nil {
				return struct{}{}, err
			}
			byID[taskID].Folders = append(byID[taskID].Folders, &f)
			return struct{}{}, nil
		}); err != nil {
		return nil, err
	}
	if _, err := query(ctx, r.conn, "what the tasks wait for",
		"SELECT h.task_id, h.waits_for_id FROM task_waits h"+join+" ORDER BY h.task_id, h.waits_for_id", args,
		func(row func(dest ...any) error) (struct{}, error) {
			var taskID, waitsForID string
			if err := row(&taskID, &waitsForID); err != nil {
				return struct{}{}, err
			}
			byID[taskID].WaitsForIds = append(byID[taskID].WaitsForIds, waitsForID)
			return struct{}{}, nil
		}); err != nil {
		return nil, err
	}
	if _, err := query(ctx, r.conn, "the criteria of the tasks",
		"SELECT h.task_id, h.id, h.text, h.done, COALESCE(h.proof_artefact_id, '') FROM task_criteria h"+join+
			" ORDER BY h.task_id, h.position", args,
		func(row func(dest ...any) error) (struct{}, error) {
			var (
				taskID string
				c      hubloov1.TaskCriterion
			)
			if err := row(&taskID, &c.Id, &c.Text, &c.Done, &c.ProofArtefactId); err != nil {
				return struct{}{}, err
			}
			byID[taskID].Criteria = append(byID[taskID].Criteria, &c)
			return struct{}{}, nil
		}); err != nil {
		return nil, err
	}
	if _, err := query(ctx, r.conn, "the lines of the intentions",
		"SELECT h.task_id, h.wanted, h.text FROM task_points h"+join+" ORDER BY h.task_id, h.wanted, h.position", args,
		func(row func(dest ...any) error) (struct{}, error) {
			var (
				taskID, text string
				wanted       bool
			)
			if err := row(&taskID, &wanted, &text); err != nil {
				return struct{}{}, err
			}
			if t := byID[taskID]; wanted {
				t.Wants = append(t.Wants, text)
			} else {
				t.NotWants = append(t.NotWants, text)
			}
			return struct{}{}, nil
		}); err != nil {
		return nil, err
	}
	if _, err := query(ctx, r.conn, "the pull requests of the tasks",
		"SELECT h.task_id, h.repository, h.number, h.title, h.url FROM task_pull_requests h"+join+
			" ORDER BY h.task_id, h.created_at, h.number", args,
		func(row func(dest ...any) error) (struct{}, error) {
			var (
				taskID string
				pr     hubloov1.TaskPullRequest
			)
			if err := row(&taskID, &pr.Repository, &pr.Number, &pr.Title, &pr.Url); err != nil {
				return struct{}{}, err
			}
			byID[taskID].PullRequests = append(byID[taskID].PullRequests, &pr)
			return struct{}{}, nil
		}); err != nil {
		return nil, err
	}
	return tasks, nil
}

func scanTask(row func(dest ...any) error) (*hubloov1.Task, error) {
	var (
		t                hubloov1.Task
		created, updated int64
	)
	if err := row(&t.Id, &t.SpaceId, &t.ParentId, &t.Title, &t.Description, &t.Status, &t.BlockedReason, &t.HasIntention, &created, &updated); err != nil {
		return nil, err
	}
	t.CreateTime, t.UpdateTime = at(created), at(updated)
	return &t, nil
}

func (r *repository) Update(ctx context.Context, userID string, t *hubloov1.Task) (*hubloov1.Task, error) {
	reason := t.GetBlockedReason()
	if t.GetStatus() != hubloov1.TaskStatus_TASK_STATUS_BLOCKED {
		reason = ""
	}
	err := database.InTx(ctx, r.conn, func(tx database.Conn) error {
		if err := change(ctx, tx, "update a task", task.ErrNotFound,
			`UPDATE tasks SET title = ?1, description = ?2, status = ?3, updated_at = ?4, blocked_reason = ?5,
				revision = revision + (title <> ?1 OR description <> ?2) WHERE id = ?6 AND user_id = ?7`,
			t.GetTitle(), t.GetDescription(), t.GetStatus(), now(), reason, t.GetId(), userID); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "DELETE FROM task_folders WHERE task_id = ?", t.GetId()); err != nil {
			return fmt.Errorf("update the folders of a task: %w", err)
		}
		for position, f := range t.GetFolders() {
			if _, err := tx.ExecContext(ctx, "INSERT INTO task_folders (task_id, position, name, path, remote, place) VALUES (?, ?, ?, ?, ?, ?)",
				t.GetId(), position, f.GetName(), f.GetPath(), f.GetRemote(), f.GetPlace()); err != nil {
				return fmt.Errorf("update the folders of a task: %w", err)
			}
		}
		if _, err := tx.ExecContext(ctx, "DELETE FROM task_waits WHERE task_id = ?", t.GetId()); err != nil {
			return fmt.Errorf("update what a task waits for: %w", err)
		}
		for _, waitsForID := range t.GetWaitsForIds() {
			if err := change(ctx, tx, "update what a task waits for", task.ErrNotFound,
				"INSERT INTO task_waits (task_id, waits_for_id) SELECT ?, id FROM tasks WHERE id = ? AND user_id = ?",
				t.GetId(), waitsForID, userID); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return r.Get(ctx, userID, t.GetId())
}

func (r *repository) Place(ctx context.Context, userID, taskID, beforeID string) error {
	return database.InTx(ctx, r.conn, func(tx database.Conn) error { //nolint:wrapcheck // says what failed
		ids, err := query(ctx, tx, "the order of the tasks", `SELECT s.id FROM tasks t
			JOIN tasks s ON s.space_id = t.space_id AND s.parent_id IS t.parent_id
			WHERE t.id = ? AND t.user_id = ? ORDER BY s.position, s.id`, []any{taskID, userID}, scanID)
		if err != nil {
			return err
		}
		return place(ctx, tx, "tasks", ids, taskID, beforeID, task.ErrNotFound)
	})
}

func (r *repository) Delete(ctx context.Context, userID, taskID string) error {
	return change(ctx, r.conn, "delete a task", task.ErrNotFound,
		"DELETE FROM tasks WHERE id = ? AND user_id = ?", taskID, userID)
}

// Whether what a task says changes with it, as SQL: the reworded of touch.
const (
	keptWords  = "0"
	otherWords = "1"
)

// touch records that a task of the user changed, or fails with ErrNotFound. reworded is an expression
// of 1 when what the task says changes too, else 0, on the row of the task and args.
func touch(ctx context.Context, conn database.Conn, userID, taskID string, when int64, reworded string, args ...any) error {
	return change(ctx, conn, "update a task", task.ErrNotFound,
		"UPDATE tasks SET updated_at = ?, revision = revision + ("+reworded+") WHERE id = ? AND user_id = ?",
		append(append([]any{when}, args...), taskID, userID)...)
}

func (r *repository) Revision(ctx context.Context, userID, taskID string) (int64, error) {
	return text(ctx, r.conn, "revision", userID, taskID, func(row func(dest ...any) error) (revision int64, err error) {
		err = row(&revision)
		return revision, err
	})
}

func (r *repository) Document(ctx context.Context, userID, taskID string) (string, error) {
	return text(ctx, r.conn, "intention", userID, taskID, scanID)
}

// text reads a column of a task Task leaves out, or fails with ErrNotFound.
func text[T any](
	ctx context.Context, conn database.Conn, column, userID, taskID string, scan func(row func(dest ...any) error) (T, error),
) (T, error) {
	var none T
	read, err := query(ctx, conn, "the "+column+" of a task",
		"SELECT "+column+" FROM tasks WHERE id = ? AND user_id = ?", []any{taskID, userID}, scan)
	if err != nil {
		return none, err
	}
	if len(read) == 0 {
		return none, task.ErrNotFound
	}
	return read[0], nil
}

func (r *repository) WriteIntention(ctx context.Context, userID, taskID string, in task.Intention) error {
	return database.InTx(ctx, r.conn, func(tx database.Conn) error { //nolint:wrapcheck // says what failed
		if err := change(ctx, tx, "write an intention", task.ErrNotFound,
			"UPDATE tasks SET intention = ?, updated_at = ?, revision = revision + 1 WHERE id = ? AND user_id = ?",
			in.Document, now(), taskID, userID); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "DELETE FROM task_points WHERE task_id = ?", taskID); err != nil {
			return fmt.Errorf("write the lines of an intention: %w", err)
		}
		for wanted, lines := range map[bool][]string{true: in.Wants, false: in.NotWants} {
			for position, line := range lines {
				if _, err := tx.ExecContext(ctx, "INSERT INTO task_points (task_id, wanted, position, text) VALUES (?, ?, ?, ?)",
					taskID, wanted, position, line); err != nil {
					return fmt.Errorf("write the lines of an intention: %w", err)
				}
			}
		}
		return nil
	})
}

func (r *repository) PutPullRequest(ctx context.Context, userID, taskID string, pr *hubloov1.TaskPullRequest) error {
	return database.InTx(ctx, r.conn, func(tx database.Conn) error { //nolint:wrapcheck // says what failed
		recorded := now()
		if err := touch(ctx, tx, userID, taskID, recorded, keptWords); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO task_pull_requests (task_id, repository, number, title, url, created_at)
			VALUES (?, ?, ?, ?, ?, ?)
			ON CONFLICT (task_id, repository, number) DO UPDATE SET title = excluded.title, url = excluded.url`,
			taskID, pr.GetRepository(), pr.GetNumber(), pr.GetTitle(), pr.GetUrl(), recorded); err != nil {
			return fmt.Errorf("record a pull request: %w", err)
		}
		return nil
	})
}

func (r *repository) AddCriterion(ctx context.Context, userID, taskID, text string) (*hubloov1.TaskCriterion, error) {
	criterionID, err := id.New("crt")
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	err = database.InTx(ctx, r.conn, func(tx database.Conn) error {
		if err := touch(ctx, tx, userID, taskID, now(), otherWords); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO task_criteria (id, task_id, position, text, done)
			SELECT ?, ?, COALESCE(MAX(position), 0) + 1, ?, 0 FROM task_criteria WHERE task_id = ?`,
			criterionID, taskID, text, taskID); err != nil {
			return fmt.Errorf("add a criterion: %w", err)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return &hubloov1.TaskCriterion{Id: criterionID, Text: text}, nil
}

func (r *repository) UpdateCriterion(ctx context.Context, userID, taskID string, c *hubloov1.TaskCriterion) error {
	reworded := "SELECT COUNT(*) FROM task_criteria c WHERE c.id = ? AND c.task_id = tasks.id AND c.text <> ?"
	return r.changeCriterion(ctx, userID, taskID, reworded, []any{c.GetId(), c.GetText()}, "update a criterion",
		"UPDATE task_criteria SET text = ?, done = ?, proof_artefact_id = NULLIF(?, '') WHERE id = ? AND task_id = ?",
		c.GetText(), c.GetDone(), c.GetProofArtefactId(), c.GetId(), taskID)
}

func (r *repository) DeleteCriterion(ctx context.Context, userID, taskID, criterionID string) error {
	return r.changeCriterion(ctx, userID, taskID, otherWords, nil, "delete a criterion",
		"DELETE FROM task_criteria WHERE id = ? AND task_id = ?", criterionID, taskID)
}

// changeCriterion runs a statement on a criterion of a task of the user, touched with reworded and its
// arguments.
func (r *repository) changeCriterion(
	ctx context.Context, userID, taskID, reworded string, rewordedArgs []any, what, statement string, args ...any,
) error {
	return database.InTx(ctx, r.conn, func(tx database.Conn) error { //nolint:wrapcheck // says what failed
		err := touch(ctx, tx, userID, taskID, now(), reworded, rewordedArgs...)
		if errors.Is(err, task.ErrNotFound) {
			return task.ErrCriterionNotFound
		}
		if err != nil {
			return err
		}
		return change(ctx, tx, what, task.ErrCriterionNotFound, statement, args...)
	})
}

func (r *repository) AddComment(ctx context.Context, userID, taskID, text string) (*hubloov1.TaskComment, error) {
	commentID, err := id.New("cmt")
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	created := now()
	err = database.InTx(ctx, r.conn, func(tx database.Conn) error {
		if err := touch(ctx, tx, userID, taskID, created, keptWords); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "INSERT INTO task_comments (id, task_id, text, created_at) VALUES (?, ?, ?, ?)",
			commentID, taskID, text, created); err != nil {
			return fmt.Errorf("add a comment: %w", err)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return &hubloov1.TaskComment{Id: commentID, Text: text, CreateTime: at(created)}, nil
}

func (r *repository) Comments(ctx context.Context, userID, taskID string) ([]*hubloov1.TaskComment, error) {
	return query(ctx, r.conn, "the comments of a task", `SELECT c.id, c.text, c.created_at FROM task_comments c
		JOIN tasks t ON t.id = c.task_id WHERE t.id = ? AND t.user_id = ? ORDER BY c.created_at, c.id`, []any{taskID, userID},
		func(row func(dest ...any) error) (*hubloov1.TaskComment, error) {
			var (
				c       hubloov1.TaskComment
				created int64
			)
			if err := row(&c.Id, &c.Text, &created); err != nil {
				return nil, err
			}
			c.CreateTime = at(created)
			return &c, nil
		})
}

const artefacts = `SELECT a.id, a.task_id, a.kind, a.name, v.version, v.file, v.url, v.media_type, v.size, v.created_at
	FROM task_artefacts a
	JOIN tasks t ON t.id = a.task_id
	JOIN task_artefact_versions v ON v.artefact_id = a.id
		AND v.version = (SELECT MAX(version) FROM task_artefact_versions WHERE artefact_id = a.id)
	WHERE t.user_id = ? AND `

func scanArtefact(row func(dest ...any) error) (*hubloov1.Artefact, error) {
	var (
		a       hubloov1.Artefact
		created int64
	)
	if err := row(&a.Id, &a.TaskId, &a.Kind, &a.Name, &a.Version, &a.Path, &a.Url, &a.MediaType, &a.Size, &created); err != nil {
		return nil, err
	}
	a.UpdateTime = at(created)
	return &a, nil
}

func (r *repository) AddArtefact(ctx context.Context, userID string, a task.NewArtefact) (*hubloov1.Artefact, error) {
	newID, err := id.New("art")
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	var added *hubloov1.Artefact
	err = database.InTx(ctx, r.conn, func(tx database.Conn) error {
		created := now()
		if err := touch(ctx, tx, userID, a.TaskID, created, keptWords); err != nil {
			return err
		}
		var artefactID string
		// The update that changes nothing makes the statement return the row already there.
		if err := tx.QueryRowContext(ctx, `INSERT INTO task_artefacts (id, task_id, kind, name) VALUES (?, ?, ?, ?)
			ON CONFLICT (task_id, kind, name) DO UPDATE SET name = excluded.name RETURNING id`,
			newID, a.TaskID, a.Kind, a.Name).Scan(&artefactID); err != nil {
			return fmt.Errorf("add an artefact: %w", err)
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO task_artefact_versions
				(artefact_id, version, file, url, media_type, size, created_at)
			SELECT ?, COALESCE(MAX(version), 0) + 1, ?, ?, ?, ?, ? FROM task_artefact_versions WHERE artefact_id = ?`,
			artefactID, a.File, a.URL, a.MediaType, a.Size, created, artefactID); err != nil {
			return fmt.Errorf("add a version of an artefact: %w", err)
		}
		found, err := query(ctx, tx, "an artefact", artefacts+"a.id = ?", []any{userID, artefactID}, scanArtefact)
		if err != nil {
			return err
		}
		added = found[0]
		return nil
	})
	if err != nil {
		return nil, err
	}
	return added, nil
}

func (r *repository) Artefacts(ctx context.Context, userID, taskID string) ([]*hubloov1.Artefact, error) {
	return query(ctx, r.conn, "the artefacts of a task", artefacts+"a.task_id = ? ORDER BY v.created_at DESC, a.id DESC",
		[]any{userID, taskID}, scanArtefact)
}

func (r *repository) AllFiles(ctx context.Context) ([]string, error) {
	return query(ctx, r.conn, "the files of the artefacts",
		"SELECT file FROM task_artefact_versions WHERE file <> ''", nil, scanID)
}
