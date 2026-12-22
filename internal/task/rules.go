package task

import (
	"slices"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// The statuses, under shorter names.
const (
	todo    = hubloov1.TaskStatus_TASK_STATUS_TODO
	running = hubloov1.TaskStatus_TASK_STATUS_RUNNING
	blocked = hubloov1.TaskStatus_TASK_STATUS_BLOCKED
	review  = hubloov1.TaskStatus_TASK_STATUS_REVIEW
	done    = hubloov1.TaskStatus_TASK_STATUS_DONE
)

// Follow returns the status a task takes as one of its sub-tasks changed, came or went: status is
// its own, subtasks are those of its direct sub-tasks now. A task left without any stops what only
// they were doing.
func Follow(status hubloov1.TaskStatus, subtasks []hubloov1.TaskStatus) hubloov1.TaskStatus {
	has := func(s hubloov1.TaskStatus) bool { return slices.Contains(subtasks, s) }
	switch {
	case len(subtasks) == 0:
		if status == running || status == blocked {
			return todo
		}
		return status
	case has(blocked):
		return blocked
	case has(running):
		return running
	case !slices.ContainsFunc(subtasks, func(s hubloov1.TaskStatus) bool { return s != done }):
		return review
	case status == todo || status == running:
		return status
	case has(review), status == blocked && has(done):
		return running
	default:
		return todo
	}
}

// SpaceStatus returns the status among those of the tasks of a space that asks the most of the
// user, unspecified for none.
func SpaceStatus(statuses []hubloov1.TaskStatus) hubloov1.TaskStatus {
	for _, s := range []hubloov1.TaskStatus{blocked, review, running, todo, done} {
		if slices.Contains(statuses, s) {
			return s
		}
	}
	return hubloov1.TaskStatus_TASK_STATUS_UNSPECIFIED
}

// Tree is the tasks of a space, by their places.
type Tree struct {
	tasks    []*hubloov1.Task
	byID     map[string]*hubloov1.Task
	children map[string][]*hubloov1.Task
}

// NewTree returns the tree of the tasks of a space, in the order the repository lists them.
func NewTree(tasks []*hubloov1.Task) *Tree {
	t := &Tree{tasks: tasks, byID: make(map[string]*hubloov1.Task, len(tasks)), children: map[string][]*hubloov1.Task{}}
	for _, it := range tasks {
		t.byID[it.GetId()] = it
		t.children[it.GetParentId()] = append(t.children[it.GetParentId()], it)
	}
	return t
}

// Task returns a task of the tree; nil for one it does not hold.
func (t *Tree) Task(taskID string) *hubloov1.Task { return t.byID[taskID] }

// Subtasks returns the direct sub-tasks of a task.
func (t *Tree) Subtasks(taskID string) []*hubloov1.Task { return t.children[taskID] }

// Under returns every task under a task, whatever its depth.
func (t *Tree) Under(taskID string) []*hubloov1.Task {
	var under []*hubloov1.Task
	for _, sub := range t.children[taskID] {
		under = append(append(under, sub), t.Under(sub.GetId())...)
	}
	return under
}

// Top returns the task at the top of the branch of a task.
func (t *Tree) Top(taskID string) *hubloov1.Task {
	it := t.byID[taskID]
	for it.GetParentId() != "" {
		it = t.byID[it.GetParentId()]
	}
	return it
}

// CanWaitFor returns the tasks a task may wait for: its siblings, then those of each task above it,
// but the ones that already wait for it.
func (t *Tree) CanWaitFor(taskID string) []string {
	var ids []string
	for it := t.byID[taskID]; it.GetParentId() != ""; it = t.byID[it.GetParentId()] {
		for _, sibling := range t.children[it.GetParentId()] {
			if sibling != it && !t.needs(sibling.GetId(), taskID) {
				ids = append(ids, sibling.GetId())
			}
		}
	}
	return ids
}

// needs tells whether a task cannot be done before another: it waits for it, holds it, or needs a
// task that does. A task is done once those under it are, and starts once those it waits for are
// done, itself or through a task above it. A task under the other needs what the other waits for,
// so needing one of them is needing it too.
func (t *Tree) needs(taskID, otherID string) bool {
	others := map[string]bool{otherID: true}
	for _, under := range t.Under(otherID) {
		others[under.GetId()] = true
	}
	seen := map[string]bool{}
	var visit func(id string) bool
	visit = func(id string) bool {
		if others[id] {
			return true
		}
		if seen[id] {
			return false
		}
		seen[id] = true
		for _, sub := range t.children[id] {
			if visit(sub.GetId()) {
				return true
			}
		}
		for it := t.byID[id]; it != nil; it = t.byID[it.GetParentId()] {
			if slices.ContainsFunc(it.GetWaitsForIds(), visit) {
				return true
			}
		}
		return false
	}
	return visit(taskID)
}
