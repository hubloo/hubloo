// Package executor runs coding agents behind one interface in our own vocabulary: a session starts
// a Run, gives it the messages of the user and receives what the agent produces as Updates. The
// implementations live in sub-packages named after their agent (claudecode).
package executor

import (
	"context"
	"errors"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

var (
	// ErrStopped is returned by a Run whose agent has exited.
	ErrStopped = errors.New("EXECUTOR_STOPPED")
	// ErrUnsupported is returned when the agent cannot do what is asked while it runs.
	ErrUnsupported = errors.New("EXECUTOR_UNSUPPORTED")
	// ErrUnknownPermission is returned when an answer names no pending permission request.
	ErrUnknownPermission = errors.New("EXECUTOR_UNKNOWN_PERMISSION")
	// ErrUnknownKind is returned when no executor runs the kind of agent asked for.
	ErrUnknownKind = errors.New("EXECUTOR_UNKNOWN_KIND")
)

// Spec is what an agent starts with.
type Spec struct {
	// UserID is the user who owns the session, on whose behalf the tools of hubloo run.
	UserID string
	// SessionID is the identifier of the session in hubloo, carried by the items and live events.
	SessionID string
	// Cwd is the folder the agent works in.
	Cwd string
	// Resume is the identifier of the session of the agent to resume, empty for a new one.
	Resume string
	// AgentSessionID is the identifier a new session of the agent takes, from NewSessionID: the
	// service records it before the agent starts. Ignored when Resume is set.
	AgentSessionID string
	// Settings are the settings of the session.
	Settings *hubloov1.SessionSettings
	// SystemPromptAppend is text added to the instructions of the agent, after those of the
	// executor itself.
	SystemPromptAppend string
}

// Executor starts agents of one kind.
type Executor interface {
	// Kind is the kind of agent it runs, as stored on the session, such as claude_code.
	Kind() string
	// NewSessionID returns an identifier for a new session of its agent, in the form the agent
	// takes, for Spec.AgentSessionID.
	NewSessionID() (string, error)
	// Start starts an agent; its Updates are produced until it exits. ctx carries the values of
	// the call but not its lifetime: the agent runs until Stop or until it exits by itself.
	Start(ctx context.Context, spec Spec) (Run, error)
}

// Run is one running agent.
type Run interface {
	// Send gives the agent a message of the user. A message waits in the queue while the agent
	// works, unless now interrupts it. Sending the same clientMessageID again changes nothing.
	Send(ctx context.Context, clientMessageID, text string, now bool) error
	// Interrupt stops what the agent does; the messages in the queue are given to it afterwards.
	Interrupt(ctx context.Context) error
	// Answer answers a pending permission request: allow runs the tool or approves the plan,
	// always allows it from now on, message tells the agent why it was refused.
	Answer(ctx context.Context, requestID string, allow, always bool, message string) error
	// SetModel changes the model; empty for the default of the machine.
	SetModel(ctx context.Context, model string) error
	// SetEffort changes the effort; ErrUnsupported when it only applies to the next start.
	SetEffort(ctx context.Context, effort string) error
	// SetPermissionMode changes the permission mode.
	SetPermissionMode(ctx context.Context, mode string) error
	// Stop ends the agent and waits until it has exited or ctx is done.
	Stop(ctx context.Context) error
	// Updates is what the agent produces, in order. It ends with an Exited and is closed then; the
	// caller reads it until it is closed.
	Updates() <-chan Update
}
