package taskservice

import (
	"context"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/taskrun"
)

// Follow gives a task the status its sub-tasks call for, then the tasks above it in turn, as a command on
// a task does, in the unit of work of tx, for what changes a status there itself. It returns the events
// it journaled. An empty taskID is no task.
func Follow(ctx context.Context, tx store.Tx, userID, taskID string) ([]*hubloov1.Event, error) {
	w := &work{ctx: ctx, tx: tx, userID: userID}
	err := w.follow(taskID)
	return w.events, err
}

// executed tells whether an execution of a task is under way: it gives the task its status then, by
// rules of its own.
func (w *work) executed(taskID string) (bool, error) {
	e, err := w.underWay(taskID)
	return e != nil, err
}

// underWay returns the execution of a task under way, nil without one.
func (w *work) underWay(taskID string) (*taskrun.Execution, error) {
	held, err := w.tx.Executions().OfTask(w.ctx, w.userID, taskID)
	if err != nil || len(held) == 0 || held[0].State == hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_ENDED {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	return held[0], nil
}

// showExecutions gives tasks of one space the latest execution of each, and those that are blocked the
// agents that block them.
func (w *work) showExecutions(tasks ...*hubloov1.Task) error {
	if len(tasks) == 0 {
		return nil
	}
	latest, err := w.tx.Executions().Latest(w.ctx, w.userID, tasks[0].GetSpaceId())
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	open, err := w.tx.Executions().Open(w.ctx, w.userID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	agents := map[string][]*hubloov1.TaskBlockedAgent{}
	for _, e := range open {
		for taskID, blocked := range e.BlockedAgents() {
			agents[taskID] = append(agents[taskID], blocked...)
		}
	}
	for _, it := range tasks {
		it.Execution = latest[it.GetId()]
		if it.GetStatus() == hubloov1.TaskStatus_TASK_STATUS_BLOCKED {
			it.BlockedAgents = agents[it.GetId()]
		}
	}
	return nil
}
