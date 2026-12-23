package taskservice

import (
	"context"
	"slices"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskrun"
)

type links struct{}

// NewLinks returns the Links, which hold nothing of their own: they work in the units of work they are
// given.
func NewLinks() Links { return links{} }

func (links) Title(ctx context.Context, tx store.Tx, userID, taskID string) (string, error) {
	it, err := tx.Tasks().Get(ctx, userID, taskID)
	return it.GetTitle(), err //nolint:wrapcheck // the error of the repository
}

func (links) Linked(ctx context.Context, tx store.Tx, userID, taskID string) ([]*hubloov1.Event, error) {
	w := &work{ctx: ctx, tx: tx, userID: userID}
	err := w.changedTask(taskID)
	return w.events, err
}

func (links) Answered(ctx context.Context, tx store.Tx, userID, sessionID, taskID string) ([]*hubloov1.Event, error) {
	w := &work{ctx: ctx, tx: tx, userID: userID}
	tree, it, err := w.tree(taskID)
	if err != nil {
		return nil, err
	}
	it, err = w.asked(tree, it, sessionID)
	if err != nil || !waits(it) || slices.ContainsFunc(tree.Subtasks(it.GetId()), waits) {
		return nil, err
	}
	it.Status = hubloov1.TaskStatus_TASK_STATUS_RUNNING
	err = w.write(tree, it, hubloov1.TaskStatus_TASK_STATUS_BLOCKED)
	return w.events, err
}

// asked returns the task a session asks its questions for, it being the one it is a chat of: the
// sub-task the one chat of an execution does, else it. The question of a session that drives an
// execution blocks it no longer, whatever its sub-tasks still wait for.
func (w *work) asked(tree *task.Tree, it *hubloov1.Task, sessionID string) (*hubloov1.Task, error) {
	e, err := w.underWay(it.GetId())
	if err != nil || e == nil || e.SessionID != sessionID {
		return it, err
	}
	for _, p := range e.Parts {
		if p.SessionID == sessionID && p.State == taskrun.PartStarted {
			return tree.Task(p.TaskID), nil
		}
	}
	if e.Blocked != taskrun.CauseAsked {
		return it, nil
	}
	e.Blocked = taskrun.CauseNone
	return it, w.tx.Executions().Save(w.ctx, w.userID, e) //nolint:wrapcheck // the error of the repository
}

// waits tells whether a task waits for an answer.
func waits(it *hubloov1.Task) bool { return it.GetStatus() == hubloov1.TaskStatus_TASK_STATUS_BLOCKED }

// showChats gives tasks the session "open the chat" shows of each: its latest, the small chat of its
// page and its reviewers left out.
func (w *work) showChats(tasks ...*hubloov1.Task) error {
	ids := make([]string, len(tasks))
	for i, it := range tasks {
		ids[i] = it.GetId()
	}
	sessions, err := w.tx.Sessions().OfTasks(w.ctx, w.userID, ids)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	latest := map[string]string{}
	for _, s := range sessions {
		aside := s.Role == hubloov1.TaskRole_TASK_ROLE_PANEL || s.Role == hubloov1.TaskRole_TASK_ROLE_REVIEWER
		if _, known := latest[s.TaskID]; !known && !aside {
			latest[s.TaskID] = s.ID
		}
	}
	for _, it := range tasks {
		it.SessionId = latest[it.GetId()]
	}
	return nil
}
