package executor

import (
	"time"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Update is something a running agent produced: one of ExecutorSessionKnown, ItemUpserted, Live,
// StateChanged, PermissionPending, PermissionResolved, ModeChanged, TurnEnded, Tasks,
// BackgroundTask, Usage, Limits and Exited.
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

// Rewound says the conversation went back to just before the message of the user
// ClientMessageID: that message and what came after left the conversation of the agent, and the
// items of the turn it interrupted come before Rewound, never after.
type Rewound struct {
	ClientMessageID string
	// Dropped are the messages of the user, by their ClientMessageID, that waited in the queue when
	// the rewind came: they left with the conversation, and the agent never gets them. The messages
	// queued after the rewind came stay in the queue.
	Dropped []string
}

// Withdrawn says a message of the user left the queue before the agent took it, as the user asked:
// the agent never gets it.
type Withdrawn struct {
	ClientMessageID string
	// ItemID is the item of the message, as ItemUpserted identified it.
	ItemID string
}

// Untaken says the agent let a message of the user go before it took it, though nobody withdrew
// it: the agent never read it, and the message is to be given again.
type Untaken struct {
	ClientMessageID string
	// ItemID is the item of the message, as ItemUpserted identified it.
	ItemID string
	// Text and Images are what the message holds, its images as the previews its item kept.
	Text   string
	Images []*hubloov1.ImagePreview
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

// BackgroundTask is a task the agent runs in the background, beside its turns, such as a command it
// left running, each time where it stands changes: once it runs in the background, then once it
// ends. A task the agent waits for is not one until it goes to the background. Its tasks end with
// the agent: none outlives the run.
type BackgroundTask struct {
	// ID identifies the task within the run.
	ID string
	// Command is what the task runs: a command line when Shell, else what the agent said of it.
	Command string
	Shell   bool
	Status  BackgroundStatus
}

// BackgroundStatus is where a background task stands.
type BackgroundStatus int

// The states of a background task. The zero value is unknown, which a task that ended without a
// word of how it ended keeps.
const (
	BackgroundUnknown BackgroundStatus = iota
	BackgroundRunning
	BackgroundSucceeded
	BackgroundFailed
	// BackgroundStopped: stopped before it ended, by the agent or with it.
	BackgroundStopped
)

// Usage is how much of its context window the agent fills, after each of its turns.
type Usage struct {
	// ContextTokens are the tokens of the conversation the model read and wrote at its last call.
	ContextTokens int64
	// ContextWindow is how many tokens the model reads at most; zero when the agent does not say.
	ContextWindow int64
}

// Limit is one limit of the subscription the agent runs on.
type Limit struct {
	// Kind names the limit as the agent does, such as five_hour or seven_day.
	Kind string
	// Fraction is the share used, from 0 to 1.
	Fraction float64
	// Reset is when the limit resets; zero when unknown.
	Reset time.Time
	// Status is where the limit stands, when the agent says it.
	Status LimitStatus
}

// LimitStatus is where a limit of the subscription stands.
type LimitStatus int

// The states of a limit. The zero value is unknown: the agent says the state of the limit that
// matters to its last call only.
const (
	LimitUnknown LimitStatus = iota
	// LimitAllowed: the agent runs within the limit.
	LimitAllowed
	// LimitWarning: the agent runs, close to the limit.
	LimitWarning
	// LimitReached: the agent may not run until the limit resets.
	LimitReached
)

// Limits is every limit of the subscription the agent knows of, each time one changes, in a
// stable order. An agent running on an API key reports none.
type Limits struct {
	Limits []Limit
}

// Taken says that the agent took messages of the user it was given out of the queue: it kept
// them in its conversation. A message that leaves the queue says so in its item instead.
type Taken struct {
	// ItemIDs are the items of the messages, as ItemUpserted identified them.
	ItemIDs []string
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
	// Cause is the error of the executor a failure stands for, such as ErrConversationNotFound
	// when the agent found no conversation to resume; nil for any other failure.
	Cause error
	// FailedWhileStopping tells that a run stopped by the service failed on its way out: it ends
	// as stopped, and only this tells, for its logs, that it failed.
	FailedWhileStopping bool
}

func (ExecutorSessionKnown) update() {}
func (ItemUpserted) update()         {}
func (Live) update()                 {}
func (StateChanged) update()         {}
func (PermissionPending) update()    {}
func (PermissionResolved) update()   {}
func (Rewound) update()              {}
func (Withdrawn) update()            {}
func (Untaken) update()              {}
func (CwdChanged) update()           {}
func (ModeChanged) update()          {}
func (TurnEnded) update()            {}
func (Tasks) update()                {}
func (BackgroundTask) update()       {}
func (Usage) update()                {}
func (Limits) update()               {}
func (Taken) update()                {}
func (Exited) update()               {}
