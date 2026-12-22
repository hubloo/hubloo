package taskrunservice

import (
	"context"
	"errors"
	"slices"

	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskservice"
)

// asked is the taskservice.Agents whose agents set a status for the user as the user does by hand.
type asked struct {
	taskservice.Agents
	engine *Engine
}

// ForUser returns agents with what follows a status the user has an agent of a chat set: a task taken out
// of running has its other agents interrupted and its execution ended, as TaskRunService.UpdateTask does.
// The agents of the executions are left out: their own tools say where the work stands.
func ForUser(agents taskservice.Agents, engine *Engine) taskservice.Agents {
	return &asked{Agents: agents, engine: engine}
}

func (a *asked) Update(ctx context.Context, by taskservice.Agent, change taskservice.Change) (revision int64, err error) {
	if change.Status == nil || by.Role != chat && by.Role != panel {
		return a.Agents.Update(ctx, by, change) //nolint:wrapcheck // the error of the tasks, whose words the agent reads
	}
	taskID := change.TaskID
	if taskID == "" {
		taskID = by.TaskID
	}
	updated := false
	left, err := a.engine.leaving(ctx, by.UserID, taskID, func() (err error) {
		updated = true
		revision, err = a.Agents.Update(ctx, by, change)
		return err //nolint:wrapcheck // the error of the tasks, whose words the agent reads
	})
	if errors.Is(err, task.ErrNotFound) && !updated {
		// The tasks say in their own words that there is nothing to change.
		return a.Agents.Update(ctx, by, change) //nolint:wrapcheck // the error of the tasks, whose words the agent reads
	}
	if err != nil {
		return 0, err
	}
	if left != nil {
		left.sessions = slices.DeleteFunc(left.sessions, func(sessionID string) bool { return sessionID == by.SessionID })
		a.engine.halt(by.UserID, left)
	}
	return revision, nil
}
