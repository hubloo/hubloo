// Package executor runs coding agents behind one interface in our own vocabulary: a session starts
// a Run, gives it the messages of the user and receives what the agent produces as Updates. The
// implementations live in sub-packages named after their agent (claudecode).
package executor

import (
	"context"
	"errors"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/worksite"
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
	// ErrInvalidAnswer is returned for an answer that does not fit its permission request, such as
	// answers to a request that asks no question, or an option the question does not propose.
	ErrInvalidAnswer = errors.New("EXECUTOR_INVALID_ANSWER")
	// ErrConversationNotFound is returned by Start when the conversation of the session to resume
	// is nowhere the agent keeps its conversations: it would fail to start.
	ErrConversationNotFound = errors.New("CONVERSATION_NOT_FOUND")
)

// Spec is what an agent starts with.
type Spec struct {
	// UserID is the user who owns the session, on whose behalf the tools of hubloo run.
	UserID string
	// SessionID is the identifier of the session in hubloo, carried by the items and live events.
	SessionID string
	// Cwd is the folder the agent works in.
	Cwd string
	// AdditionalDirectories are the absolute paths of the folders the agent works in besides Cwd,
	// such as the worksites of the other projects of a task; none for most sessions.
	AdditionalDirectories []string
	// ReadOnlyDirectories are the absolute paths of the folders the agent reads besides those, and whose
	// files its tools never edit.
	ReadOnlyDirectories []string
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
	// Worksite is the site the agent works in, Cwd being its folder: the executor plugs into its
	// agent what the provider of the site asks of agents, such as the guard of Colony. The zero
	// value is the folder of the session, which asks nothing.
	Worksite worksite.Site
	// TaskID is the task the session is a chat of, empty for an ordinary session.
	TaskID string
	// TaskRole is what the session does for its task, unspecified for an ordinary session: the
	// executor gives its agent the tools (agenttools.TaskTool) and the text (tasktext.Text) of the
	// role.
	TaskRole hubloov1.TaskRole
	// Aside tells an agent started beside the session to answer a question about it, given no
	// message: the executor plugs into it nothing that acts on the session as it starts or stops,
	// such as Remember, which would take it for the session starting or ending.
	Aside bool
}

// Answer is the answer of the user to a permission request of the agent.
type Answer struct {
	// RequestID is the request it answers.
	RequestID string
	// Allow runs the tool, gives the agent the answers to its questions, or approves its plan.
	Allow bool
	// Always allows the tool from now on, kept where the agent suggests, usually the project's local
	// settings.
	Always bool
	// Message tells the agent why it was refused.
	Message string
	// Answers are the answers to the questions of the request, exactly one per question, required
	// with Allow.
	Answers []*hubloov1.QuestionAnswer
	// Feedback refuses the tool, without Allow, with what to change: the agent reads it and goes
	// on, such as with a plan to rework.
	Feedback string
}

// Image is an image given to the agent with a message of the user.
type Image struct {
	// MediaType is the type of the image: image/png, image/jpeg, image/gif or image/webp.
	MediaType string
	// Data is the image the agent reads.
	Data []byte
	// Preview is the small copy of the image the conversation keeps in its place.
	Preview *hubloov1.ImagePreview
}

// Executor starts agents of one kind.
type Executor interface {
	// Kind is the kind of agent it runs, as stored on the session, such as claude_code.
	Kind() string
	// NewSessionID returns an identifier for a new session of its agent, in the form the agent
	// takes, for Spec.AgentSessionID.
	NewSessionID() (string, error)
	// Start starts an agent; its Updates are produced until it exits. ctx carries the values of
	// the call but not its lifetime: the agent runs until Stop or until it exits by itself. It
	// fails with ErrConversationNotFound when the conversation to resume is missing.
	Start(ctx context.Context, spec Spec) (Run, error)
}

// Run is one running agent.
type Run interface {
	// Send gives the agent a message of the user, its text and its images, which the agent reads
	// before the text and whose previews its item carries. While the agent works, the message waits
	// in the queue until the agent takes it, in between two steps of its turn or once the turn
	// ends, unless now interrupts the turn for it. Sending the same clientMessageID again changes
	// nothing.
	Send(ctx context.Context, clientMessageID, text string, images []Image, now bool) error
	// SendAgain gives the agent again a message of the user that this agent or one before it was
	// given and did not take: the agent before may have written it in the conversation without
	// answering it, and an agent drops a message its conversation already holds, so it goes under
	// an identifier of its own. Otherwise as Send, never now.
	SendAgain(ctx context.Context, clientMessageID, text string, images []Image) error
	// Interrupt stops what the agent does, once it has every message given before; the messages in
	// the queue come next, all together, in the order they were given. queued are the messages of
	// the user that waited in the queue as the user stopped the agent, by the identifier the app
	// gave them: a turn one of them opened since goes on, the user having stopped the turn before
	// it; a turn that only took one of them in stops, the agent putting the message back in its
	// queue when the model had not begun to answer it.
	Interrupt(ctx context.Context, queued []string) error
	// Answer answers a pending permission request: a tool, questions or a plan.
	Answer(ctx context.Context, answer Answer) error
	// SetModel changes the model; empty for the default of the machine. ErrUnsupported when the
	// change only applies to the next start.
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
