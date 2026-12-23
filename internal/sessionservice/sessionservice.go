// Package sessionservice drives the agent sessions of the users: it creates them, runs their agent
// on an executor, keeps what the agent produces as items and durable events, publishes them to
// the live clients, and answers the commands of the app. Every call is scoped to a user.
package sessionservice

import (
	"context"
	"errors"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/datadir"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
)

// Module provides the SessionService, which resumes the sessions that were running when the
// service starts, in the background once their state is right, and stops their agents when it
// stops, and the SessionUpdater and the Cards of the tools of the agent. It resolves once the
// folders of the sessions made before the service resolved them.
var Module = fx.Module("sessionservice",
	fx.Provide(NewSessionService, NewSessionUpdater, NewCompletions, NewCards),
	fx.Invoke(func(lc fx.Lifecycle, s SessionService) {
		lc.Append(fx.Hook{OnStart: s.Resume, OnStop: s.Shutdown})
	}),
	fx.Invoke(func(
		lc fx.Lifecycle, st store.Store, b bus.Bus, sessions session.SessionRepository, users user.UserRepository,
		dir datadir.Lock, log zerolog.Logger,
	) {
		r := NewFolderResolver(st, b, sessions, users, dir.Dir, session.FolderTimeout, log)
		lc.Append(fx.Hook{OnStart: r.Start, OnStop: r.Stop})
	}),
)

var (
	// ErrInvalidArgument is returned for a request the app got wrong; its text says what.
	ErrInvalidArgument = errors.New("INVALID_ARGUMENT")
	// ErrPermissionNotFound is returned for an answer to a question the agent no longer waits for.
	ErrPermissionNotFound = errors.New("PERMISSION_NOT_FOUND")
	// ErrUnavailable is returned when the agent of a session cannot be started.
	ErrUnavailable = errors.New("EXECUTOR_UNAVAILABLE")
	// ErrShuttingDown is returned for a command that needs an agent while the service stops.
	ErrShuttingDown = errors.New("SHUTTING_DOWN")
	// ErrSessionLive is returned for a message to an imported session whose conversation another
	// process, such as the executor in a terminal, still writes: two agents would write it at once.
	ErrSessionLive = errors.New("SESSION_LIVE")
	// ErrFolderMissing is returned for a message to a session whose folder is gone and whose agent
	// does not run: a new agent cannot start there.
	ErrFolderMissing = errors.New("FOLDER_MISSING")

	// errMessageKept says an agent that could not start failed its session with the message it was
	// to take kept in the conversation, the notice of the failure after it.
	errMessageKept = errors.New("MESSAGE_KEPT")
)

// SessionService creates and drives the sessions of the users. A command that carries the
// identifier the app gave it applies once per user and session: given again, it changes nothing
// and answers as the first time.
type SessionService interface {
	// Create creates a session and answers it starting; its agent starts behind the answer and is
	// given the first message, its images as Send gives them, and an agent that cannot start fails
	// the session, which its events tell. The secrets the app sealed for the service in its
	// settings are opened and kept as those sent in clear are. Settings that carry secrets both
	// sealed and in clear, sealed secrets that do not open, and secrets in clear on a request ctx
	// does not mark local (identity.IsLocal) are refused with ErrInvalidArgument. A session may be a
	// chat of a task, or its small chat, which works in the folder itself; any other role is refused
	// with ErrInvalidArgument, and a task that does not exist with the error of the tasks. The agent of
	// a chat of a task may start before its user said anything: the first message is then the one the
	// service writes and signs for that start (tasktext.Start), and a request with a message of its own
	// is refused with ErrInvalidArgument.
	Create(ctx context.Context, userID string, req *hubloov1.CreateSessionRequest) (*hubloov1.Session, error)
	// List returns a page of the sessions of the user and the cursor of the stream.
	List(ctx context.Context, userID string, req *hubloov1.ListSessionsRequest) (*hubloov1.ListSessionsResponse, error)
	// Get returns a session.
	Get(ctx context.Context, userID, sessionID string) (*hubloov1.Session, error)
	// Update renames a session, or changes its model, effort or permission mode, for the agent that
	// runs and the next ones. The effort applies only when an agent starts: a waiting agent is
	// started again with it, and the answer says when a working one takes it at its next start.
	Update(ctx context.Context, userID string, req *hubloov1.UpdateSessionRequest) (*hubloov1.UpdateSessionResponse, error)
	// Send gives the agent a message, starting it again when it is not running; the message waits
	// in the queue while the agent works. Its images go to the agent and their previews to its
	// item; images beyond the limits the model takes (attachment.Check), or a text longer than
	// MaxText, refuse the message with ErrInvalidArgument. It brings an archived session back and
	// reopens a done one. It takes an imported session back from the import, with the settings of
	// the request when it has none, and refuses it with ErrSessionLive while another process writes
	// its conversation. Settings in the request are refused as Create refuses them, secrets in
	// clear on a request not marked local included, whether or not the session takes them; their
	// sealed secrets are opened as Create opens them. A session whose folder is gone is refused
	// with ErrFolderMissing when its agent would start. An agent that cannot start fails the
	// session, the message kept in its conversation with the notice of the failure: the message is
	// sent, and a repeat of it changes nothing. A failure that cannot be recorded, or a running
	// agent that cannot take the message, refuses it with ErrUnavailable, the message kept nowhere.
	// A message without images that names cards of the session still waiting
	// (req.AnswersCardIds, the cards the app showed waiting as the user sent it) answers those
	// instead, in the words of the user: it is kept in the conversation and given to no agent.
	// Any other message answers none, so that one sent before a card reached the app never answers
	// it: it goes to the agent, queued behind its cards, or cancels them first when it is sent now.
	Send(ctx context.Context, userID string, req *hubloov1.SendMessageRequest) error
	// Withdraw takes a message of the user out of the queue before the agent takes it, its item
	// withdrawn, and tells whether it did: false when the agent took it first, or no agent runs.
	Withdraw(ctx context.Context, userID string, req *hubloov1.WithdrawMessageRequest) (bool, error)
	// SendNow has the agent take a message of the user waiting in its queue at once: the turn under
	// way makes way for it, and the messages waiting go with it, in the order they were sent. It
	// tells whether the message still waited: false when the agent took it first, or no agent runs.
	// The cards that wait are cancelled first.
	SendNow(ctx context.Context, userID string, req *hubloov1.SendMessageNowRequest) (bool, error)
	// Interrupt stops what the agent does; the messages in the queue go to it afterwards. A turn
	// that one of the messages the request names as queued opened since goes on: the user stopped
	// the turn before it. The cards that wait are cancelled first.
	Interrupt(ctx context.Context, userID string, req *hubloov1.InterruptSessionRequest) error
	// Answer answers a question of the agent: a tool to allow, questions, a plan. An answer that
	// does not fit the question is refused with ErrInvalidArgument, one the agent no longer waits
	// for with ErrPermissionNotFound.
	Answer(ctx context.Context, userID string, req *hubloov1.AnswerPermissionRequest) error
	// AnswerCard gives a card that asks the answer of the user, or declines it with req.Decline, the
	// reason in the comment of the answer: the tool that waits for it returns. A card nothing waits
	// for, as once its agent stopped waiting or the service started again, is refused with
	// card.ErrCardNotWaiting; an answer the card refuses, none for a card not declined, or one in
	// words, which only a message gives (Send), with an error that wraps card.ErrInvalidAnswer, the
	// card still waiting; a comment longer than MaxText with ErrInvalidArgument. None changes
	// anything.
	AnswerCard(ctx context.Context, userID string, req *hubloov1.AnswerCardRequest) error
	// ActOnCard sends the agent a message for the button of a card the user clicked, as Send sends
	// one, but for the cards that wait, which it leaves waiting: its text is a sentence in English
	// naming the button and the card, and its item names them. A card or a button the session does
	// not hold is refused with card.ErrCardNotFound. The card itself is left as it is.
	ActOnCard(ctx context.Context, userID string, req *hubloov1.ActOnCardRequest) error
	// OpenForTask opens a session for a task, starting, and answers it: its site is prepared behind the
	// answer, and its first message starts its agent. It refuses what Create refuses, and a folder that
	// cannot be read, with ErrInvalidArgument, and a session to take the settings of that is gone with
	// session.ErrNotFound.
	OpenForTask(ctx context.Context, userID string, o TaskSession) (*hubloov1.Session, error)
	// WaitPlaced waits, while ctx lets it, until the site of a session just opened is prepared, by the
	// recovery of the session after a restart that cut it short.
	WaitPlaced(ctx context.Context, sessionID string) error
	// Tell gives the agent of a session a message another agent or the service wrote, as Send gives one
	// of the user: its item names m.Sender, and it answers nothing the agent waits for the user for.
	Tell(ctx context.Context, userID, sessionID string, m *hubloov1.UserMessage) error
	// ArchiveAutomatically is Archive for an archive of the service rather than of the user.
	ArchiveAutomatically(ctx context.Context, userID, sessionID string) error
	// Stop ends the agent of a session; its next message starts it again where it stopped.
	Stop(ctx context.Context, userID string, req *hubloov1.StopSessionRequest) error
	// Complete marks a session as done.
	Complete(ctx context.Context, userID string, req *hubloov1.CompleteSessionRequest) (*hubloov1.Session, error)
	// MarkRead records that the user has seen the session up to now.
	MarkRead(ctx context.Context, userID string, req *hubloov1.MarkReadRequest) error
	// Archive archives a session and ends its agent.
	Archive(ctx context.Context, userID string, req *hubloov1.ArchiveSessionRequest) error
	// Duplicate creates a session in the folder and with the settings of a session, its title too,
	// with an empty conversation and no agent: its first message starts one. The duplicate of a
	// session of a task is a chat of that task, as is a fork.
	Duplicate(ctx context.Context, userID string, req *hubloov1.DuplicateSessionRequest) (*hubloov1.Session, error)
	// Delete deletes a session for good, with its sub-agents, their items and what the journal kept
	// of them, and ends its agent behind the answer; a session event marked deleted tells the
	// clients to forget each. A sub-agent alone is refused with ErrInvalidArgument. The import of
	// the history leaves the conversations of the sessions deleted alone from then on. The cards
	// that wait are cancelled.
	Delete(ctx context.Context, userID string, req *hubloov1.DeleteSessionRequest) error
	// Unarchive brings an archived session back.
	Unarchive(ctx context.Context, userID string, req *hubloov1.UnarchiveSessionRequest) error
	// ListModels returns the models the agent of a session can switch to, starting the agent when
	// it is not running.
	ListModels(ctx context.Context, userID string, req *hubloov1.ListModelsRequest) (*hubloov1.ListModelsResponse, error)
	// ListCommands returns the slash commands and the skills of the agent of a session, starting
	// the agent when it is not running.
	ListCommands(ctx context.Context, userID string, req *hubloov1.ListCommandsRequest) (*hubloov1.ListCommandsResponse, error)
	// SuggestFiles returns the files of the folder the agent of a session works in that match a
	// query.
	SuggestFiles(ctx context.Context, userID string, req *hubloov1.SuggestFilesRequest) (*hubloov1.SuggestFilesResponse, error)
	// Rewind takes a session back to just before a message of the user, and withdraws the items of
	// the messages the conversation drops. The cards that wait are cancelled first.
	Rewind(ctx context.Context, userID string, req *hubloov1.RewindSessionRequest) (*hubloov1.RewindSessionResponse, error)
	// Fork starts a new session with the conversation of a session before a message of the user.
	Fork(ctx context.Context, userID string, req *hubloov1.ForkSessionRequest) (*hubloov1.ForkSessionResponse, error)
	// ListItems returns a page of the items of a session, of every agent or of the one its scope
	// picks; it fails with ErrInvalidArgument for the scope of a sub-agent without one.
	ListItems(ctx context.Context, userID string, req *hubloov1.ListItemsRequest) (*hubloov1.ListItemsResponse, error)
	// Unlink makes the chats of the tasks taskIDs ordinary sessions, but for their small chats, which it
	// deletes for good, in the unit of work of tx, which deletes the tasks. It returns them all, for
	// StopBehind once the unit of work is kept, with the session events it journaled there.
	Unlink(ctx context.Context, tx store.Tx, userID string, taskIDs []string) (sessionIDs []string, events []*hubloov1.Event, err error)
	// StopBehind stops the agents of sessions as Stop does, or as Delete does for those deleted, behind
	// the answer of the request that asks it.
	StopBehind(userID string, sessionIDs []string)
	// Resume starts again the agents of the sessions that were working when the service stopped,
	// and marks lost the cards left waiting, which no tool waits for any more. It returns once their
	// state is right; the following of the sessions and the start of their agents run in the
	// background, a command on a session waiting for the recovery of its own.
	Resume(ctx context.Context) error
	// Shutdown stops every agent, leaving their sessions as they are so that Resume finds them, the
	// cards that wait still waiting, and cancels the background work of Resume and the work left
	// behind the answers; it waits for all of it until ctx is done.
	Shutdown(ctx context.Context) error
}
