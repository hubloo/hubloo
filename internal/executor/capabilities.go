package executor

import (
	"context"
	"errors"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// The capabilities are what a Run may do beyond the Run interface: each is its own interface, so
// that an executor whose agent cannot do it simply does not implement it. A caller finds them with
// a type assertion on the Run.

// ErrRefused is returned when the agent refuses a request, such as a rewind to a message it does
// not hold or to files it kept no checkpoint of; the error says why.
var ErrRefused = errors.New("EXECUTOR_REFUSED")

// RefusalError is ErrRefused with the reason the agent gave. An executor keeps of the reason what
// names the request, such as the identifier of a message: never a quote, a path, or what the user
// or the model wrote.
type RefusalError struct {
	// Reason is why the agent refused, as it said it.
	Reason string
}

func (r *RefusalError) Error() string { return ErrRefused.Error() + ": " + r.Reason }

// Is makes a RefusalError ErrRefused.
func (r *RefusalError) Is(target error) bool { return target == ErrRefused }

// RefusalReason returns the reason of the refusal err holds, empty when it holds none.
func RefusalReason(err error) string {
	if refusal, ok := errors.AsType[*RefusalError](err); ok {
		return refusal.Reason
	}
	return ""
}

// Describer is an Executor that tells which agent it would start now, such as the path and the
// version of its executable: what the agent offers changes with it.
type Describer interface {
	// Describe returns a description of the agent it would start now, the same as long as the agent
	// is the same.
	Describe(ctx context.Context) (string, error)
}

// ModelLister is a Run whose agent tells the models it can switch to.
type ModelLister interface {
	// Models returns the models, in the order of the menu of the composer: by provider, then by
	// family from the most to the least capable, then by version from the newest; and the model
	// and the effort the agent runs when it is given none, empty when it cannot tell.
	Models(ctx context.Context) (*hubloov1.ListModelsResponse, error)
}

// CommandLister is a Run whose agent tells the slash commands and the skills it offers.
type CommandLister interface {
	// Commands returns the commands and the skills the user can type after a slash; those that
	// work only in a terminal are left out.
	Commands(ctx context.Context) ([]*hubloov1.Command, error)
}

// RewindResult is what a rewind changed in the files.
type RewindResult struct {
	// FilesChanged are the files that got back their content, or were deleted.
	FilesChanged []string
	// Insertions are the lines put back.
	Insertions int
	// Deletions are the lines taken out.
	Deletions int
	// SkippedLinks are the files left as they are because a link, or a folder that moved, stands
	// at their path.
	SkippedLinks int
}

// Rewinder is a Run that can take its session back to a message of the user.
type Rewinder interface {
	// Rewind takes the session back to just before the message of the user clientMessageID: that
	// message and what came after leave the conversation, the files the agent edited since get
	// back their content, or both, as mode says. The turn under way is interrupted first. What the
	// commands of the agent changed, such as those it ran in a shell, is not restored. The Run goes
	// on, and the next message continues from there; withdrawing the items of the dropped messages
	// is the caller's. ErrRefused when the agent cannot, such as for a message it does not hold;
	// the result then still says what changed in the files, when the files were brought back but
	// the conversation could not be.
	Rewind(ctx context.Context, clientMessageID string, mode hubloov1.RewindMode) (RewindResult, error)
}

// Withdrawer is a Run that can take a message of the user out of its queue before the agent
// takes it.
type Withdrawer interface {
	// Withdraw takes the message of the user clientMessageID out of the queue and tells whether it
	// did: false when the agent took it first, or never had it. A message withdrawn posts Withdrawn
	// in the order of the updates, and the agent never gets it.
	Withdraw(ctx context.Context, clientMessageID string) (bool, error)
}

// NowSender is a Run that can have the agent take a message of the user waiting in its queue at
// once.
type NowSender interface {
	// SendNow has the agent take the message of the user clientMessageID, waiting in its queue, at
	// once, as the send-now key of Claude Code does: the turn under way makes way for it, and the
	// messages waiting go with it, in the order they were given. Nothing changes once the agent
	// took it in.
	SendNow(ctx context.Context, clientMessageID string) error
}

// Continuer is a Run that can go on with the turn a restart or a crash cut short.
type Continuer interface {
	// Continue asks the agent, started again where its session stood, to go on with the turn it
	// was in when it stopped. The request opens a turn as a message of the user does, or waits in
	// the queue while the agent works, but the conversation shows no message of the user for it.
	Continue(ctx context.Context) error
}

// Forker is a Run that can copy its conversation into a new session.
type Forker interface {
	// Fork copies the conversation before the message of the user clientMessageID into a new
	// session of the agent, and returns its identifier, to start a Run with as Spec.Resume; empty
	// when nothing comes before the message, and the new session starts afresh. The session of
	// the Run is left untouched.
	Fork(ctx context.Context, clientMessageID string) (string, error)
}
