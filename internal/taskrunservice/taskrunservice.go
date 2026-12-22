// Package taskrunservice runs the executions of the tasks: it launches them, opens the sessions that do
// the work, gives them their messages, and follows what becomes of them. What is kept decides alone,
// never a conversation, so that an execution goes on after a restart where it stood.
package taskrunservice

import (
	"context"

	"go.uber.org/fx"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Module provides the TaskRunService, which takes the executions under way up again once the sessions
// are back on their feet, and stops following them with the service; what the tools of the agents act
// on; and the folders of the sessions of the tasks. It comes after the module of the sessions, whose
// start its own follows.
var Module = fx.Module("taskrunservice",
	fx.Provide(NewEngine, NewAgents, NewFolders, New),
	fx.Invoke(func(lc fx.Lifecycle, s TaskRunService) {
		lc.Append(fx.Hook{OnStart: s.Resume, OnStop: s.Shutdown})
	}),
)

// TaskRunService runs the executions of the tasks of the users. Every call is scoped to a user: a task
// of another does not exist.
type TaskRunService interface {
	// Start launches the execution of a task: it opens the session that drives it, with the settings of
	// the request, and answers the task running. A command given again answers the task as it is. It
	// refuses with taskrun.ErrRunning, taskrun.ErrNothingToExecute, taskrun.ErrNoFolder, and the errors
	// of the sessions for settings they refuse.
	Start(ctx context.Context, userID string, req *hubloov1.StartExecutionRequest) (*hubloov1.Task, error)
	// Pause keeps new sub-tasks from starting; those that run go to their end. It fails with
	// taskrun.ErrNotRunning without an execution under way.
	Pause(ctx context.Context, userID, taskID string) (*hubloov1.Task, error)
	// ResumeExecution goes on with an execution, the sub-tasks added or put back to do since included.
	// It fails with taskrun.ErrNotRunning without an execution under way.
	ResumeExecution(ctx context.Context, userID, taskID string) (*hubloov1.Task, error)
	// UpdateTask is taskservice.TaskService.UpdateTask for a change the user makes: a task that leaves
	// running, whatever its new status, has its agents and those of its sub-tasks interrupted, and its
	// execution ended, the sub-tasks that ran going back to do.
	UpdateTask(ctx context.Context, userID string, req *hubloov1.UpdateTaskRequest) (*hubloov1.Task, error)
	// Resume follows the executions of every user, and takes up again those under way: what follows from
	// them is computed again, and each agent is given only what it was not.
	Resume(ctx context.Context) error
	// Shutdown stops following the executions, which stay as they are for Resume, and waits for what it
	// began, until ctx is done.
	Shutdown(ctx context.Context) error
}
