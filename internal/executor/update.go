package executor

import (
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Update is something a running agent produced: one of ExecutorSessionKnown, ItemUpserted, Live,
// StateChanged, PermissionPending, PermissionResolved, ModeChanged, TurnEnded, Tasks and Exited.
type Update interface {
	update()
}

// ExecutorSessionKnown gives the identifier of the session in the agent, kept to resume it.
type ExecutorSessionKnown struct {
	// ExecutorSessionID is the identifier the agent gave its session.
	ExecutorSessionID string
	// Model is the model the agent runs.
	Model string
}

// ItemUpserted adds an item to the conversation or replaces the item with the same id. The
// executor fills the id, the session, the creation time and the content; the position is the
// storage's to assign on the first upsert. An item upserted without content is withdrawn: the
// agent replaced the message it came from, as after a refusal, and the app no longer shows it.
type ItemUpserted struct {
	Item *hubloov1.Item
}

// Live is a passing state: text being written, what the agent does right now.
type Live struct {
	Event *hubloov1.LiveEvent
}

// StateChanged says what the session now does.
type StateChanged struct {
	State hubloov1.SessionState
}

// PermissionPending says the agent waits for an answer to a question.
type PermissionPending struct {
	Request *hubloov1.PermissionRequest
}

// PermissionResolved says a question of the agent no longer waits: it was answered, or the agent
// stopped waiting for the answer.
type PermissionResolved struct {
	Request *hubloov1.PermissionRequest
	// Allowed tells whether the tool may run or the plan was approved; false when cancelled.
	Allowed bool
}

// ModeChanged gives the permission mode the agent now runs in, which is not always the one asked
// for.
type ModeChanged struct {
	Mode string
}

// CwdChanged gives the folder the agent works in now, when it starts and whenever it moves, as
// into a worktree it made.
type CwdChanged struct {
	Cwd string
}

// TurnEnded says the agent finished its turn and gives the hand back, after the TurnEnded item.
type TurnEnded struct {
	// Error tells whether the turn ended on an error.
	Error bool
}

// Task is a task the agent keeps for itself.
type Task struct {
	// ID identifies the task within the session.
	ID string
	// Subject says what the task is.
	Subject string
	// ActiveForm says what the agent does while the task is in progress.
	ActiveForm string
	// Status is pending, in_progress or completed.
	Status string
}

// Tasks is the whole list of the tasks of the agent, each time it changes; the inspector shows it,
// never the conversation.
type Tasks struct {
	Tasks []Task
}

// The reasons an agent exits.
const (
	// ExitDone: the agent ended on its own.
	ExitDone = "done"
	// ExitStopped: the agent was stopped.
	ExitStopped = "stopped"
	// ExitFailed: the agent failed.
	ExitFailed = "failed"
	// ExitLost: the agent ended without saying why, as when its process crashed.
	ExitLost = "lost"
)

// Exited is the last update of a run.
type Exited struct {
	// Reason is one of ExitDone, ExitStopped, ExitFailed and ExitLost.
	Reason string
	// Error is what failed, when it failed.
	Error string
}

func (ExecutorSessionKnown) update() {}
func (ItemUpserted) update()         {}
func (Live) update()                 {}
func (StateChanged) update()         {}
func (PermissionPending) update()    {}
func (PermissionResolved) update()   {}
func (CwdChanged) update()           {}
func (ModeChanged) update()          {}
func (TurnEnded) update()            {}
func (Tasks) update()                {}
func (Exited) update()               {}
