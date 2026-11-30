package builtin

import (
	"context"
	"fmt"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/view"
)

type tasksBlock struct{}

// NewTasks returns the block of the tasks of the agent, shown only when it keeps some.
func NewTasks() module.Block {
	return tasksBlock{}
}

func (tasksBlock) ID() string   { return "tasks" }
func (tasksBlock) Order() int32 { return orderTasks }
func (tasksBlock) Requires() []module.Capability {
	return []module.Capability{module.CapabilityTasks}
}

var taskStatuses = map[module.TaskStatus]hubloov1.StatusKind{
	module.TaskPending: hubloov1.StatusKind_STATUS_KIND_TASK_PENDING,
	module.TaskActive:  hubloov1.StatusKind_STATUS_KIND_TASK_ACTIVE,
	module.TaskDone:    hubloov1.StatusKind_STATUS_KIND_TASK_DONE,
}

func (tasksBlock) Compute(ctx context.Context, in module.Input) (*hubloov1.View, error) {
	if in.Tasks == nil {
		return nil, nil
	}
	tasks, err := in.Tasks.Tasks(ctx, in.SessionID)
	if err != nil {
		return nil, fmt.Errorf("read the tasks: %w", err)
	}
	rows := make([]*hubloov1.View, 0, len(tasks))
	for _, t := range tasks {
		if t.Status == module.TaskUnknown {
			continue
		}
		rows = append(rows, view.Row(&hubloov1.Row{
			Status: taskStatuses[t.Status],
			Text:   t.Text,
			Muted:  t.Status == module.TaskDone,
		}))
	}
	if len(rows) == 0 {
		return nil, nil
	}
	return view.Section("Tâches", "", rows...), nil
}
