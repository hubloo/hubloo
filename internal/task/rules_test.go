package task_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
)

const (
	none    = hubloov1.TaskStatus_TASK_STATUS_UNSPECIFIED
	todo    = hubloov1.TaskStatus_TASK_STATUS_TODO
	running = hubloov1.TaskStatus_TASK_STATUS_RUNNING
	blocked = hubloov1.TaskStatus_TASK_STATUS_BLOCKED
	review  = hubloov1.TaskStatus_TASK_STATUS_REVIEW
	done    = hubloov1.TaskStatus_TASK_STATUS_DONE
)

func TestATaskFollowsItsSubtasks(t *testing.T) {
	for name, c := range map[string]struct {
		status   hubloov1.TaskStatus
		subtasks []hubloov1.TaskStatus
		want     hubloov1.TaskStatus
	}{
		"blocked as soon as one is":                   {running, []hubloov1.TaskStatus{running, blocked, done}, blocked},
		"running while one is":                        {todo, []hubloov1.TaskStatus{todo, running}, running},
		"running again once none is blocked":          {blocked, []hubloov1.TaskStatus{running, done}, running},
		"to do again once none is blocked":            {blocked, []hubloov1.TaskStatus{todo, todo}, todo},
		"under way once none is blocked, some done":   {blocked, []hubloov1.TaskStatus{done, todo}, running},
		"under way once none is blocked, one ready":   {blocked, []hubloov1.TaskStatus{review, todo}, running},
		"in review once all are done":                 {running, []hubloov1.TaskStatus{done, done}, review},
		"to do again when a sub-task comes":           {done, []hubloov1.TaskStatus{done, todo}, todo},
		"running again when one goes back to review":  {review, []hubloov1.TaskStatus{done, review}, running},
		"as it was while some are left":               {running, []hubloov1.TaskStatus{done, todo}, running},
		"to do when its sub-tasks all went":           {blocked, nil, todo},
		"done when the sub-tasks of a done task went": {done, nil, done},
	} {
		t.Run(name, func(t *testing.T) { assert.Equal(t, c.want, task.Follow(c.status, c.subtasks)) })
	}
}

func TestASpaceShowsWhatAsksTheMost(t *testing.T) {
	assert.Equal(t, blocked, task.SpaceStatus([]hubloov1.TaskStatus{done, review, blocked, running}))
	assert.Equal(t, review, task.SpaceStatus([]hubloov1.TaskStatus{running, review}))
	assert.Equal(t, running, task.SpaceStatus([]hubloov1.TaskStatus{todo, running}))
	assert.Equal(t, done, task.SpaceStatus([]hubloov1.TaskStatus{done}))
	assert.Equal(t, none, task.SpaceStatus(nil))
}

// share is a task cut in a design and a development, itself cut in three.
func share(waits map[string][]string) *task.Tree {
	parents := []struct{ id, parent string }{
		{"share", ""}, {"design", "share"}, {"dev", "share"}, {"model", "dev"}, {"routes", "dev"}, {"screen", "dev"}, {"other", ""},
	}
	tasks := make([]*hubloov1.Task, 0, len(parents))
	for _, p := range parents {
		tasks = append(tasks, &hubloov1.Task{Id: p.id, ParentId: p.parent, WaitsForIds: waits[p.id]})
	}
	return task.NewTree(tasks)
}

func TestATaskMayWaitForItsSiblingsAndThoseAbove(t *testing.T) {
	tree := share(nil)

	assert.Equal(t, []string{"routes", "screen", "design"}, tree.CanWaitFor("model"))
	assert.Equal(t, []string{"dev"}, tree.CanWaitFor("design"))
	assert.Empty(t, tree.CanWaitFor("share"))
}

func TestATaskNeverWaitsForOneThatNeedsIt(t *testing.T) {
	t.Run("a sibling that waits for it", func(t *testing.T) {
		tree := share(map[string][]string{"routes": {"model"}})
		assert.Equal(t, []string{"screen", "design"}, tree.CanWaitFor("model"))
	})
	t.Run("a sibling that waits for it through another", func(t *testing.T) {
		tree := share(map[string][]string{"routes": {"model"}, "screen": {"routes"}})
		assert.Equal(t, []string{"design"}, tree.CanWaitFor("model"))
	})
	t.Run("a task that waits for the one above it", func(t *testing.T) {
		tree := share(map[string][]string{"design": {"dev"}})
		assert.Equal(t, []string{"routes", "screen"}, tree.CanWaitFor("model"))
	})
	t.Run("a task whose sub-task waits for it", func(t *testing.T) {
		tree := share(map[string][]string{"model": {"design"}})
		assert.Empty(t, tree.CanWaitFor("design"))
	})
	t.Run("one it waits for already stays", func(t *testing.T) {
		tree := share(map[string][]string{"screen": {"routes"}})
		assert.Equal(t, []string{"model", "routes", "design"}, tree.CanWaitFor("screen"))
	})
}

func TestTheTreeKnowsWhatIsUnderATask(t *testing.T) {
	tree := share(nil)

	var under []string
	for _, it := range tree.Under("share") {
		under = append(under, it.GetId())
	}
	assert.Equal(t, []string{"design", "dev", "model", "routes", "screen"}, under)
	assert.Equal(t, "share", tree.Top("routes").GetId())
	assert.Nil(t, tree.Task("gone"))
	assert.Len(t, tree.Subtasks("dev"), 3)
}
