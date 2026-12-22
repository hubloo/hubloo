package sessionservice

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/rs/zerolog"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/worksite"
)

// The codes of the failures a session records, beside those of the errors of claude.
const (
	// CodeStartFailed: the agent could not be started.
	CodeStartFailed = "EXECUTOR_START_FAILED"
	// CodeAgentFailed: the agent failed while it worked.
	CodeAgentFailed = "AGENT_FAILED"
	// CodeAgentLost: the agent stopped unexpectedly too many times in a row.
	CodeAgentLost = "AGENT_LOST"
)

// maxLoggedError bounds the error of a lost agent in the logs: how its process ended, which never
// holds a prompt, but may be long.
const maxLoggedError = 500

// startTimeout bounds the start of the agent of a new session behind the answer, as the app bounds
// a request: a start that hangs, on a claude that never answers its version, would hold the lock of
// the session for good.
const startTimeout = 30 * time.Second

// Why a run is stopped by the service rather than ending by itself.
const (
	stopNone = iota
	// stopUser: the user stopped the agent, or archived the session.
	stopUser
	// stopShutdown: the service stops; the session stays as it is, for Resume to find.
	stopShutdown
)

// liveRun is the agent that runs for a session, and what the service keeps of it while it runs.
// Only the goroutine reading its updates touches its maps.
type liveRun struct {
	userID    string
	sessionID string
	run       executor.Run
	log       zerolog.Logger
	// model and effort are the model and the effort the agent says it runs with, when the session
	// names none; nil until it says, which it does once it started and each time it gives its menu
	// of the models.
	model, effort atomic.Pointer[string]
	// done is closed once the last update of the run has been applied.
	done chan struct{}
	// stop says why the service stops the run; guarded by the mu of the service.
	stop int
	// deleted tells that the session of the run is being deleted: what the agent says from then on
	// is dropped. applying is held while an update is applied, so that the deletion waits for the
	// update under way before it removes the session.
	deleted  atomic.Bool
	applying sync.Mutex
	// endDropped tells that the run ended while its session was being deleted, its end dropped with
	// the rest; guarded by the mu of the service.
	endDropped bool
	// folderNoticed tells whether the conversation says, or is about to say, that the folder of
	// the run is gone, folderNotice that the notice waits for the message of the user
	// folderNoticeFor, the next one the loop keeps when that is empty; guarded by the mu of the
	// service.
	folderNoticed, folderNotice bool
	folderNoticeFor             string

	// items maps the identifiers the executor gives its items to those the repository gave them.
	items map[string]string
	// streamed holds the text of each item text deltas append to, by the identifier of the
	// repository: it places the next delta, and gives a page read while the agent writes the
	// text the repository does not keep yet. The loop of the run writes it under streamedMu, under
	// which ListItems reads it.
	streamedMu sync.Mutex
	streamed   map[string]*streamedText
	// pending holds the questions the agent waits an answer for, the oldest first.
	pending []*hubloov1.PermissionRequest
	// queued holds the messages of the user that wait in the queue of the agent, the identifier
	// the app gave each by the identifier the executor gave its item. The loop of the run writes it
	// under queuedMu, under which a withdrawal reads it.
	queuedMu sync.Mutex
	queued   map[string]string
	// withdrawn holds the items a rewind took out of the conversation, by the identifier the
	// repository gave them: a later update of them is ignored.
	withdrawn map[string]bool
	// givenAgain holds the messages of the user given again once the agent let them go, by the
	// identifier the app gave them; guarded by the loop of the run.
	givenAgain map[string]bool
	// actions holds the buttons of cards the messages given to the agent were sent by, by the
	// identifier the app gave each message: the agent says nothing of them, and their items name
	// them. A command writes it under actionsMu, under which the loop of the run reads it.
	actionsMu sync.Mutex
	actions   map[string]*hubloov1.CardActionRef
	// signatures holds what the items of the messages the user did not write say of them, who wrote each
	// and whether it is hidden, by the identifier it was given, as actions holds the buttons; guarded by
	// actionsMu.
	signatures map[string]signature
	// rewinding holds, by the message of the user a rewind goes back to, the channel that gets the
	// outcome of the withdrawal of the items the rewind dropped; guarded by rewindMu.
	rewindMu  sync.Mutex
	rewinding map[string]chan rewindOutcome
	// inTurn tells whether the agent is in a turn, from the first time it works to the end of the
	// turn, waits for answers included.
	inTurn bool
	// cut tells that the agent was asked to go on with a turn an agent before it stopped in the
	// middle of, until a turn ends: a run lost before it begins that turn leaves it still to go on
	// with.
	cut atomic.Bool
	// sends counts the messages given to the agent, all through give; applied counts the items of
	// the user its loop applied. The agent is idle only when both agree: a message given but not
	// yet applied is about to start a turn, and a restart then would drop it.
	sends   atomic.Int64
	applied atomic.Int64
	// rested is what applied counted as the agent last became idle, -1 while it is in a turn: it rests
	// while that is every message given to it.
	rested atomic.Int64
	// folders are those the agent was given as it started, besides its own.
	folders OtherFolders
}

// streamedText is the text of an item as the agent writes it: the length of the text the repository
// keeps, and what the text deltas added past it since.
type streamedText struct {
	kept int64
	past strings.Builder
}

// keepText records that the repository now keeps length bytes of the text of an item, the text
// deltas sent so far included.
func (lr *liveRun) keepText(itemID string, length int64) {
	lr.streamedMu.Lock()
	defer lr.streamedMu.Unlock()
	lr.streamed[itemID] = &streamedText{kept: length}
}

// streamText adds the text of a delta to an item, and returns where it starts in the text of the
// item.
func (lr *liveRun) streamText(itemID, text string) int64 {
	lr.streamedMu.Lock()
	defer lr.streamedMu.Unlock()
	st := lr.streamed[itemID]
	if st == nil {
		st = &streamedText{}
		lr.streamed[itemID] = st
	}
	offset := st.kept + int64(st.past.Len())
	st.past.WriteString(text)
	return offset
}

// streamedPast returns the text the deltas added to an item past the kept bytes of its text a page
// read: empty when they added none, or when the repository keeps another text of the item since.
// The string shares the bytes of the builder, which later deltas only append to.
func (lr *liveRun) streamedPast(itemID string, kept int64) string {
	lr.streamedMu.Lock()
	defer lr.streamedMu.Unlock()
	st := lr.streamed[itemID]
	if st == nil || st.kept != kept {
		return ""
	}
	return st.past.String()
}

// queue records that the message of the user clientMessageID, whose item the executor names
// executorID, waits in the queue of the agent.
func (lr *liveRun) queue(executorID, clientMessageID string) {
	lr.queuedMu.Lock()
	defer lr.queuedMu.Unlock()
	lr.queued[executorID] = clientMessageID
}

// unqueue records that the message of the user whose item the executor names executorID no
// longer waits in the queue of the agent.
func (lr *liveRun) unqueue(executorID string) {
	lr.queuedMu.Lock()
	defer lr.queuedMu.Unlock()
	delete(lr.queued, executorID)
}

// waits tells whether the message of the user clientMessageID waits in the queue of the agent.
func (lr *liveRun) waits(clientMessageID string) bool {
	lr.queuedMu.Lock()
	defer lr.queuedMu.Unlock()
	for _, id := range lr.queued {
		if id == clientMessageID {
			return true
		}
	}
	return false
}

// act records that the message of the user clientMessageID, about to be given to the agent, was
// sent by the button ref of a card.
func (lr *liveRun) act(clientMessageID string, ref *hubloov1.CardActionRef) {
	lr.actionsMu.Lock()
	defer lr.actionsMu.Unlock()
	lr.actions[clientMessageID] = ref
}

// action returns the button of a card the message of the user clientMessageID was sent by, nil for
// a message the user typed.
func (lr *liveRun) action(clientMessageID string) *hubloov1.CardActionRef {
	lr.actionsMu.Lock()
	defer lr.actionsMu.Unlock()
	return lr.actions[clientMessageID]
}

// signature is what the item of a message says of it when the user did not write it: who did, nil for
// the user, and whether no app shows it.
type signature struct {
	sender *hubloov1.MessageSender
	hidden bool
}

// sign records the signature of the message m, about to be given to the agent.
func (lr *liveRun) sign(m *hubloov1.UserMessage) {
	if m.GetSender() == nil {
		return
	}
	lr.actionsMu.Lock()
	defer lr.actionsMu.Unlock()
	lr.signatures[m.GetClientMessageId()] = signature{sender: m.GetSender(), hidden: m.GetHidden()}
}

// signature returns the signature of the message clientMessageID.
func (lr *liveRun) signature(clientMessageID string) signature {
	lr.actionsMu.Lock()
	defer lr.actionsMu.Unlock()
	return lr.signatures[clientMessageID]
}

// give gives the agent of a run a message of the user and its images, counted for the restarts.
func (lr *liveRun) give(ctx context.Context, clientMessageID, text string, images []executor.Image, now bool) error {
	lr.sends.Add(1)
	if err := lr.run.Send(ctx, clientMessageID, text, images, now); err != nil {
		lr.sends.Add(-1)
		return err //nolint:wrapcheck // the error of the executor, which its callers wrap
	}
	return nil
}

// giveAgain gives the agent of a run again a message of the user an agent was given and did not
// take, counted for the restarts: under an identifier of its own, since the agent before may have
// written it in the conversation, where the agent would drop it.
func (lr *liveRun) giveAgain(ctx context.Context, clientMessageID, text string, images []executor.Image) error {
	lr.sends.Add(1)
	if err := lr.run.SendAgain(ctx, clientMessageID, text, images); err != nil {
		lr.sends.Add(-1)
		return err //nolint:wrapcheck // the error of the executor, which its callers wrap
	}
	return nil
}

// settled tells whether every message given to the agent of a run has come back as an item.
func (lr *liveRun) settled() bool {
	return lr.sends.Load() == lr.applied.Load()
}

// run returns the agent that runs for a session, nil when none does.
func (s *service) run(sessionID string) *liveRun {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.runs[sessionID]
}

// ensureRun returns the agent that runs for a session, starting it when none does: a new agent, or
// the agent of the session resumed where it stopped. first is the message the agent is to take
// once started, kept in the conversation when it cannot start; nil when none.
func (s *service) ensureRun(ctx context.Context, userID, sessionID string, first *hubloov1.UserMessage) (*liveRun, error) {
	unlock := s.starting.lock(sessionID)
	defer unlock()
	return s.ensureRunLocked(ctx, userID, sessionID, first)
}

// ensureRunLocked is ensureRun for a caller that holds the lock of the session.
func (s *service) ensureRunLocked(ctx context.Context, userID, sessionID string, first *hubloov1.UserMessage) (*liveRun, error) {
	s.mu.Lock()
	lr, closing := s.runs[sessionID], s.closing
	s.mu.Unlock()
	// The agent of a deleted session is not given anything more: the session is looked for again.
	if lr != nil && !lr.deleted.Load() {
		return lr, nil
	}
	if closing {
		return nil, ErrShuttingDown
	}
	return s.start(ctx, userID, sessionID, first, nil)
}

// start starts the agent of a session; the caller holds the lock of the session. onStart, when not
// nil, runs with the run once the agent started, before any of its updates is applied. Without one,
// the messages an agent that is gone never said it took are settled first: only a recovery, through
// startWithQueue, gives them again, and a later one must not give them to an agent that never lost
// them.
func (s *service) start(
	ctx context.Context, userID, sessionID string, first *hubloov1.UserMessage, onStart func(*liveRun),
) (*liveRun, error) {
	sess, err := s.sessions.Get(ctx, userID, sessionID)
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	agentSessionID, started, err := s.sessions.ExecutorSessionID(ctx, userID, sessionID)
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	// The agent resumes the session it started; one it never started, it starts with the
	// identifier the session claimed.
	resume := ""
	if started {
		resume = agentSessionID
	}
	log := s.log.With().Str("session_id", sessionID).Logger()
	exec, err := s.executors.Get(sess.GetKind())
	var site worksite.Site
	if err == nil {
		site, err = s.place(ctx, userID, sess, started)
	}
	if err == nil {
		var run executor.Run
		folders := s.additional(ctx, userID, sess)
		run, err = exec.Start(ctx, executor.Spec{
			UserID: userID, SessionID: sessionID, Cwd: site.Dir, Resume: resume, AgentSessionID: agentSessionID,
			Settings: ExecutorSettings(sess.GetSettings()), SystemPromptAppend: site.Instructions, Worksite: site,
			TaskID: sess.GetTaskId(), TaskRole: sess.GetTaskRole(), AdditionalDirectories: folders.Works,
			ReadOnlyDirectories: folders.Reads,
		})
		if err == nil {
			lr := &liveRun{
				userID: userID, sessionID: sessionID, run: run, log: log, done: make(chan struct{}),
				items: map[string]string{}, streamed: map[string]*streamedText{}, queued: map[string]string{},
				withdrawn: map[string]bool{}, givenAgain: map[string]bool{},
				rewinding: map[string]chan rewindOutcome{}, actions: map[string]*hubloov1.CardActionRef{},
				signatures: map[string]signature{}, folders: folders,
			}
			s.mu.Lock()
			if s.closing {
				// The service began to stop meanwhile: this agent would outlive it.
				s.mu.Unlock()
				if err := run.Stop(context.WithoutCancel(ctx)); err != nil {
					log.Warn().Err(err).Msg("stop an agent started while the service stops")
				}
				return nil, ErrShuttingDown
			}
			s.runs[sessionID] = lr
			s.loops.Add(1)
			s.mu.Unlock()
			if onStart != nil {
				onStart(lr)
			} else if err := s.settleGiven(context.WithoutCancel(ctx), userID, sessionID); err != nil {
				log.Error().Err(err).Msg("settle the messages a previous agent never took")
			}
			s.follow(ctx, userID, sess)
			go s.loop(lr) //nolint:gosec // the updates outlive the request that started the run
			if sess.GetSettings().GetModel() == "" || sess.GetSettings().GetEffort() == "" {
				s.learnRunning(lr)
			}
			if sess.GetEffortPending() {
				// The agent starts with the settings of the session: no effort waits any more.
				if _, err := s.change(context.WithoutCancel(ctx), userID, sessionID, "", func(sess *hubloov1.Session) bool {
					sess.EffortPending = false
					return true
				}); err != nil {
					log.Error().Err(err).Msg("record that the effort applies")
				}
			}
			return lr, nil
		}
	}
	s.mu.Lock()
	closing := s.closing
	s.mu.Unlock()
	if closing && (first == nil || ctx.Err() != nil) {
		// The start was cut short by the stop of the service: the session stays as it is, for
		// Resume to find, and its caller keeps the message.
		log.Info().Err(err).Msg("agent not started, the service stops")
		return nil, ErrShuttingDown
	}
	log.Warn().Err(err).Msg("start the agent")
	recorded := s.fail(context.WithoutCancel(ctx), userID, sessionID, startFailure(err), first)
	if first != nil && recorded {
		return nil, fmt.Errorf("%w: %w: %w", ErrUnavailable, errMessageKept, err)
	}
	return nil, fmt.Errorf("%w: %w", ErrUnavailable, err)
}

// renewFolders stops the agent of a session of a task that rests when its task touches a folder the agent
// was not given, for the message about to come to start it again: an agent takes its folders only as it
// starts. One at work, in the background too, goes on with those it has. The caller holds the lock of the
// session.
func (s *service) renewFolders(ctx context.Context, userID, sessionID string) error {
	lr := s.run(sessionID)
	if lr == nil || lr.rested.Load() != lr.sends.Load() || s.inspector.WorksBehind(sessionID) {
		return nil
	}
	sess, err := s.sessions.Get(ctx, userID, sessionID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if !s.additional(ctx, userID, sess).beyond(lr.folders) {
		return nil
	}
	if idle, err := s.idle(ctx, userID, sess); err != nil || !idle {
		return err
	}
	return s.stopRunLocked(ctx, sessionID)
}

// stopRun stops the agent of a session, when one runs, and waits until its last update has been
// applied.
func (s *service) stopRun(ctx context.Context, sessionID string) error {
	unlock := s.starting.lock(sessionID)
	defer unlock()
	return s.stopRunLocked(ctx, sessionID)
}

// stopRunLocked is stopRun for a caller that holds the lock of the session.
func (s *service) stopRunLocked(ctx context.Context, sessionID string) error {
	s.mu.Lock()
	lr := s.runs[sessionID]
	if lr != nil && lr.stop == stopNone {
		lr.stop = stopUser
	}
	// A run that ends while the user stops it is not started again: its end is being applied, and
	// its resume reads the flag.
	if lr != nil || s.exiting[sessionID] {
		s.stopped[sessionID] = true
	}
	delete(s.resumes, sessionID)
	s.mu.Unlock()
	if lr == nil {
		return nil
	}
	return s.halt(ctx, lr)
}

// forgetResumes starts the count of the resumes of a session over, as when the user starts its
// agent again.
func (s *service) forgetResumes(sessionID string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.resumes, sessionID)
}

// halt stops a run and waits for its last update.
func (s *service) halt(ctx context.Context, lr *liveRun) error {
	if err := lr.run.Stop(ctx); err != nil {
		return fmt.Errorf("stop the agent: %w", err)
	}
	select {
	case <-lr.done:
		return nil
	case <-ctx.Done():
		return fmt.Errorf("wait for the agent to stop: %w", ctx.Err())
	}
}

// startBehind starts the agent of a new session behind the answer that created it, and gives it
// first, the message it starts with, nil when none: the start reads the folder with git and
// launches the runner, which takes seconds the app would wait for before it shows the session.
// The lock of the session is taken before the answer and held until the agent has first, so that
// a message sent meanwhile comes after it.
func (s *service) startBehind(userID, sessionID string, first *hubloov1.UserMessage, images []executor.Image) {
	unlock := s.starting.lock(sessionID)
	prep := s.beginPreparing(sessionID)
	start := func() {
		defer unlock()
		if s.prepare(prep, userID, sessionID) {
			// A deletion, an archive or a stop took the session over: its agent does not start, and
			// the message stays in the conversation for the user to send again.
			if _, err := s.sessions.Get(s.backgroundCtx, userID, sessionID); err == nil && first != nil {
				s.keep(context.WithoutCancel(s.backgroundCtx), userID, sessionID, first)
			}
			return
		}
		ctx, cancel := context.WithTimeout(s.backgroundCtx, startTimeout)
		defer cancel()
		s.startFirst(ctx, userID, sessionID, first, images)
	}
	s.mu.Lock()
	closing := s.closing
	if !closing {
		s.behind.Go(start)
	}
	s.mu.Unlock()
	if closing {
		// No agent starts once the service stops, which start finds at once.
		start()
	}
}

// startFirst starts the agent of a new session and gives it first, nil when none; the caller holds
// the lock of the session. A message the agent cannot be given stays in the conversation, for the
// user to send again.
func (s *service) startFirst(
	ctx context.Context, userID, sessionID string, first *hubloov1.UserMessage, images []executor.Image,
) {
	log := s.log.With().Str("session_id", sessionID).Logger()
	lr, err := s.ensureRunLocked(ctx, userID, sessionID, first)
	if err != nil {
		log.Warn().Err(err).Msg("start the agent of a new session")
		if first != nil && !errors.Is(err, errMessageKept) {
			// A start cut short, as by the stop of the service, failed no session with the message.
			s.keep(context.WithoutCancel(ctx), userID, sessionID, first)
		}
		return
	}
	if first == nil {
		return
	}
	lr.sign(first)
	if err := lr.give(ctx, first.GetClientMessageId(), first.GetText(), images, false); err != nil {
		log.Warn().Err(err).Msg("give the first message to the agent")
		s.keep(context.WithoutCancel(ctx), userID, sessionID, first)
	}
}

// drop marks the agent of a session being deleted, when one runs, and returns it: it is not started
// again, and what it says from then on is dropped. It returns once the update under way is applied,
// so that nothing of the agent is written once the session is deleted. The caller holds the lock of
// the session.
func (s *service) drop(sessionID string) *liveRun {
	s.mu.Lock()
	lr := s.runs[sessionID]
	if lr != nil && lr.stop == stopNone {
		lr.stop = stopUser
	}
	if lr != nil || s.exiting[sessionID] {
		s.stopped[sessionID] = true
	}
	delete(s.resumes, sessionID)
	s.mu.Unlock()
	if lr == nil {
		return nil
	}
	lr.deleted.Store(true)
	lr.applying.Lock()
	defer lr.applying.Unlock()
	return lr
}

// undrop takes back the mark of drop on a run whose session the deletion failed to remove: what the
// agent says is kept again, and an end it had meanwhile is recorded; what it said meanwhile is lost.
// The caller holds the lock of the session.
func (s *service) undrop(ctx context.Context, lr *liveRun) {
	s.mu.Lock()
	lr.deleted.Store(false)
	ended := lr.endDropped
	s.mu.Unlock()
	if !ended {
		return
	}
	if _, err := s.change(ctx, lr.userID, lr.sessionID, "", settle); err != nil {
		lr.log.Error().Err(err).Msg("record that the agent ended")
	}
	if err := s.settleGiven(ctx, lr.userID, lr.sessionID); err != nil {
		lr.log.Error().Err(err).Msg("record that the agent is done with its messages")
	}
}

// stopBehind stops the agent of a deleted session behind the answer of the deletion: it may take
// seconds to end what it was doing, which the app need not wait for. A service stopping stops it
// with the others.
func (s *service) stopBehind(lr *liveRun, sessionID string, site worksite.Site) {
	if lr == nil && site.Provider == "" {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closing {
		return
	}
	s.behind.Go(func() {
		if lr != nil {
			if err := s.halt(s.backgroundCtx, lr); err != nil {
				// The worksite stays with its provider rather than go under an agent still in it.
				lr.log.Warn().Err(err).Msg("stop the agent of a deleted session")
				return
			}
		}
		if site.Provider == "" {
			return
		}
		ctx, cancel := context.WithTimeout(s.backgroundCtx, releaseTimeout)
		defer cancel()
		if _, err := s.sites.Release(ctx, site, false); err != nil {
			s.log.Warn().Str("session_id", sessionID).Str("worksite", site.Name).Str("code", codeOf(err, "RELEASE_FAILED")).
				Msg("let the worksite of a deleted session go: it stays with its provider")
		}
	})
}

// loop applies the updates of a run, in order, until its last one. The updates outlive the
// request that started the run: they are applied whatever happens to it.
func (s *service) loop(lr *liveRun) {
	defer s.loops.Done()
	defer close(lr.done)
	ctx := context.Background()
	exited := executor.Exited{Reason: executor.ExitLost}
	for update := range lr.run.Updates() {
		if e, ok := update.(executor.Exited); ok {
			exited = e
			continue
		}
		lr.applying.Lock()
		if !lr.deleted.Load() {
			if err := s.apply(ctx, lr, update); err != nil {
				lr.log.Error().Err(err).Type("update", update).Msg("keep an update of the agent")
			}
		}
		lr.applying.Unlock()
	}
	s.exited(ctx, lr, exited)
}

// apply keeps one update of a run, and gives it to the inspector.
func (s *service) apply(ctx context.Context, lr *liveRun, update executor.Update) error {
	s.inspector.Apply(ctx, lr.userID, lr.sessionID, update)
	switch u := update.(type) {
	case executor.ExecutorSessionKnown:
		if err := s.sessions.SetExecutorSessionID(ctx, lr.userID, lr.sessionID, u.ExecutorSessionID); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		s.journal.claims.Claimed(ctx, lr.userID, u.ExecutorSessionID)
		return nil
	case executor.ItemUpserted:
		return s.upsert(ctx, lr, u.Item)
	case executor.Taken:
		return s.taken(ctx, lr, u.ItemIDs)
	case executor.Live:
		s.live(lr, u.Event)
		return nil
	case executor.StateChanged:
		return s.state(ctx, lr, u.State)
	case executor.ModeChanged:
		return s.mode(ctx, lr, u.Mode)
	case executor.Rewound:
		return s.rewound(ctx, lr, u)
	case executor.Withdrawn:
		return s.withdrawn(ctx, lr, u.ItemID)
	case executor.Untaken:
		return s.untaken(ctx, lr, u)
	case executor.PermissionPending:
		return s.permissionPending(ctx, lr, u.Request)
	case executor.PermissionResolved:
		return s.permissionResolved(ctx, lr, u.Request)
	case executor.TurnEnded:
		s.mu.Lock()
		delete(s.resumes, lr.sessionID)
		s.mu.Unlock()
		lr.cut.Store(false)
		return s.turnEnded(ctx, lr, u)
	default:
		// The tasks, the usage and the limits are for the inspector only.
		return nil
	}
}

// upsert keeps an item of the agent and journals it. The repository gives the identifiers: the one
// of the executor maps to it for the life of the run.
func (s *service) upsert(ctx context.Context, lr *liveRun, it *hubloov1.Item) error {
	executorID := it.GetId()
	if lr.withdrawn[lr.items[executorID]] {
		return nil
	}
	stored := proto.CloneOf(it)
	stored.Id = lr.items[executorID]
	stored.SessionId = lr.sessionID
	if m := stored.GetUserMessage(); m != nil {
		if ref := lr.action(m.GetClientMessageId()); ref != nil {
			m.CardAction = proto.CloneOf(ref)
		}
		signed := lr.signature(m.GetClientMessageId())
		m.Sender, m.Hidden = proto.CloneOf(signed.sender), signed.hidden
	}
	// A message of the user leaving the queue takes its place in the conversation when the agent
	// takes it, after what the agent wrote meanwhile: its item queued is withdrawn for a new one.
	var left *hubloov1.Item
	if _, waits := lr.queued[executorID]; waits && !stored.GetUserMessage().GetQueued() {
		left = &hubloov1.Item{Id: stored.GetId(), SessionId: lr.sessionID, Content: stored.GetContent()}
		stored.Id, stored.CreateTime = "", nil
	}
	if stored.GetId() == "" {
		// The repository dates a new item itself, and positions it after the others.
		stored.Position = 0
	}
	// The run knows whether the message waits in the queue before its item is published: a
	// withdrawal the user asks on seeing it finds it there.
	if m := stored.GetUserMessage(); m != nil && m.GetQueued() {
		lr.queue(executorID, m.GetClientMessageId())
	} else {
		lr.unqueue(executorID)
	}
	err := s.journal.run(ctx, lr.userID, func(w *work) error {
		if left != nil {
			if err := w.withdraw(left); err != nil {
				return err
			}
		}
		if err := w.tx.Items().Upsert(w.ctx, lr.userID, stored); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		seq, err := w.item(stored)
		if err != nil {
			return err
		}
		if !agentWrote(stored) {
			return nil
		}
		return w.wrote(lr.sessionID, seq)
	})
	if err != nil {
		return err
	}
	if _, known := lr.items[executorID]; !known && stored.GetUserMessage() != nil {
		lr.applied.Add(1)
		defer s.writeFolderNotice(ctx, lr, stored.GetUserMessage().GetClientMessageId())
	}
	lr.items[executorID] = stored.GetId()
	if text, ok := deltaText(stored); ok {
		lr.keepText(stored.GetId(), int64(len(text)))
	}
	return nil
}

// taken records that the agent took the messages of the user of the items the executor
// identifies as executorIDs, so that no agent is given them again.
func (s *service) taken(ctx context.Context, lr *liveRun, executorIDs []string) error {
	return s.journal.run(ctx, lr.userID, func(w *work) error {
		for _, executorID := range executorIDs {
			id := lr.items[executorID]
			if id == "" || lr.withdrawn[id] {
				continue
			}
			it, err := w.tx.Items().Get(w.ctx, lr.userID, id)
			if err != nil {
				return err //nolint:wrapcheck // the error of the repository
			}
			if err := w.acknowledge(it); err != nil {
				return err
			}
		}
		return nil
	})
}

// awaitRewind returns the channel that gets the outcome of the withdrawal of the items of a rewind
// to the message clientMessageID once the loop of the run did it, and the function that forgets
// it, for a rewind that never comes to that.
func (lr *liveRun) awaitRewind(clientMessageID string) (<-chan rewindOutcome, func()) {
	lr.rewindMu.Lock()
	defer lr.rewindMu.Unlock()
	outcome := make(chan rewindOutcome, 1)
	lr.rewinding[clientMessageID] = outcome
	return outcome, func() {
		lr.rewindMu.Lock()
		defer lr.rewindMu.Unlock()
		if lr.rewinding[clientMessageID] == outcome {
			delete(lr.rewinding, clientMessageID)
		}
	}
}

// rewindOutcome is how the withdrawal of the items a rewind dropped went: the messages of the user
// it took out of the queue, and its error.
type rewindOutcome struct {
	queued []*hubloov1.UserMessage
	err    error
}

// rewound withdraws, in the order of the updates of the run, the items from the message of the
// user a rewind went back to: the tail of the turn it interrupted is kept by now, and any later
// update of them is ignored. The messages that waited in the queue when the rewind came leave with
// the conversation; those queued since stay, for the agent that takes over.
func (s *service) rewound(ctx context.Context, lr *liveRun, rewound executor.Rewound) (err error) {
	var queued []*hubloov1.UserMessage
	defer func() {
		lr.rewindMu.Lock()
		defer lr.rewindMu.Unlock()
		if outcome, ok := lr.rewinding[rewound.ClientMessageID]; ok {
			outcome <- rewindOutcome{queued: queued, err: err}
			delete(lr.rewinding, rewound.ClientMessageID)
		}
	}()
	left := map[string]bool{}
	for _, id := range rewound.Dropped {
		left[id] = true
	}
	var dropped []*hubloov1.Item
	err = s.journal.run(ctx, lr.userID, func(w *work) error {
		before, from, err := w.split(lr.sessionID, rewound.ClientMessageID)
		if err != nil {
			return err
		}
		// Back before the first message, the conversation starts again: so does its title, which
		// the next turn gives anew. One the service started stands before that message already.
		if len(from) > 0 && firstMessage(before) == "" && !startedByService(before) {
			if err := w.untitle(lr.sessionID); err != nil {
				return err
			}
		}
		dropped, queued = nil, nil
		for _, it := range from {
			if m := it.GetUserMessage(); m.GetQueued() {
				if !left[m.GetClientMessageId()] {
					continue
				}
				left := proto.CloneOf(m)
				left.Queued = false
				queued = append(queued, left)
			}
			if err := w.withdraw(it); err != nil {
				return err
			}
			dropped = append(dropped, it)
		}
		return nil
	})
	if err != nil {
		queued = nil
		return err
	}
	for _, it := range dropped {
		lr.withdrawn[it.GetId()] = true
	}
	for executorID, id := range lr.items {
		if lr.withdrawn[id] {
			lr.unqueue(executorID)
		}
	}
	return nil
}

// withdrawn withdraws the item of a message of the user the agent never took, out of its queue or
// let go before it started, in the order of the updates of the run; a later update of it is
// ignored, and a message the agent took stays. The run knows its item, however many items came
// since.
func (s *service) withdrawn(ctx context.Context, lr *liveRun, executorID string) error {
	id, ok := lr.items[executorID]
	if !ok || lr.withdrawn[id] {
		return nil
	}
	err := s.journal.run(ctx, lr.userID, func(w *work) error {
		it, err := w.tx.Items().Get(w.ctx, w.userID, id)
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if m := it.GetUserMessage(); !m.GetQueued() && !m.GetUnacknowledged() {
			return nil
		}
		return w.withdraw(it)
	})
	if err != nil {
		return err
	}
	lr.withdrawn[id] = true
	lr.unqueue(executorID)
	return nil
}

// untaken withdraws the item of a message of the user the agent let go before it took it, though
// nobody withdrew it, and gives the message again, its images as the previews its item kept: the
// item of the message given again takes its place after what the agent wrote. A message let go a
// second time is not given again, which would never end: it stays in the conversation as a message
// the agent never got, for the user to see, with the button of a card it was the click of.
func (s *service) untaken(ctx context.Context, lr *liveRun, u executor.Untaken) error {
	if err := s.withdrawn(ctx, lr, u.ItemID); err != nil {
		return err
	}
	signed := lr.signature(u.ClientMessageID)
	undelivered := &hubloov1.UserMessage{
		ClientMessageId: u.ClientMessageID, Text: u.Text, Images: u.Images, CardAction: lr.action(u.ClientMessageID),
		Sender: signed.sender, Hidden: signed.hidden,
	}
	if lr.givenAgain[u.ClientMessageID] {
		lr.log.Warn().Msg("the agent let a message given again go: it stays undelivered")
		s.keep(context.WithoutCancel(ctx), lr.userID, lr.sessionID, undelivered)
		return nil
	}
	lr.givenAgain[u.ClientMessageID] = true
	images := fromPreviews(u.Images)
	if err := lr.giveAgain(ctx, u.ClientMessageID, u.Text, images); err != nil {
		lr.log.Warn().Err(err).Msg("give again a message the agent let go")
		s.keep(context.WithoutCancel(ctx), lr.userID, lr.sessionID, undelivered)
	}
	return nil
}

// agentWrote tells whether an item is something the agent wrote for the user to see: its own
// answer or a plan; the actions and the sub-agents are not.
func agentWrote(it *hubloov1.Item) bool {
	if it.GetAgentId() != "" {
		return false
	}
	switch content := it.GetContent().(type) {
	case *hubloov1.Item_AgentText:
		return content.AgentText.GetText() != ""
	case *hubloov1.Item_Plan:
		return true
	default:
		return false
	}
}

// setDeltaText sets the text of an item the text deltas append to.
func setDeltaText(it *hubloov1.Item, text string) {
	switch content := it.GetContent().(type) {
	case *hubloov1.Item_AgentText:
		content.AgentText.Text = text
	case *hubloov1.Item_Plan:
		content.Plan.Text = text
	}
}

// withStreamed gives the items of a page the agent of their session is writing the text the text
// deltas added past what the repository keeps: a reader that opens the conversation meanwhile reads
// it from its start, not from the deltas that come after.
func (s *service) withStreamed(userID, sessionID string, items []*hubloov1.Item) []*hubloov1.Item {
	lr := s.run(sessionID)
	if lr == nil || lr.userID != userID {
		return items
	}
	for i, it := range items {
		text, ok := deltaText(it)
		if !ok {
			continue
		}
		past := lr.streamedPast(it.GetId(), int64(len(text)))
		if past == "" {
			continue
		}
		written := proto.CloneOf(it)
		setDeltaText(written, text+past)
		items[i] = written
	}
	return items
}

// deltaText returns the text of an item the text deltas append to, when it has one.
func deltaText(it *hubloov1.Item) (string, bool) {
	switch content := it.GetContent().(type) {
	case *hubloov1.Item_AgentText:
		return content.AgentText.GetText(), true
	case *hubloov1.Item_Plan:
		return content.Plan.GetText(), true
	default:
		return "", false
	}
}

// live publishes a passing state without journaling it. A text delta names its item by the
// identifier of the repository and is placed in its text; one of an item not kept yet is dropped,
// since the app could not place it.
func (s *service) live(lr *liveRun, ev *hubloov1.LiveEvent) {
	out := proto.CloneOf(ev)
	out.SessionId = lr.sessionID
	if delta := out.GetTextDelta(); delta != nil {
		itemID, ok := lr.items[delta.GetItemId()]
		if !ok {
			return
		}
		delta.ItemId = itemID
		delta.Offset = lr.streamText(itemID, delta.GetText())
	}
	s.journal.bus.Publish(lr.userID, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Live{Live: out}})
}

// state records what the session does now. An agent that becomes idle with an effort waiting for
// it is started again with it.
func (s *service) state(ctx context.Context, lr *liveRun, state hubloov1.SessionState) error {
	// The agent takes the next message of its queue once a turn ends: in between it does not wait
	// for the user, who would otherwise be told so once per message queued.
	if state == hubloov1.SessionState_SESSION_STATE_WAITING && len(lr.queued) > 0 && len(lr.pending) == 0 {
		return nil
	}
	s.mu.Lock()
	shutdown := lr.stop == stopShutdown
	s.mu.Unlock()
	if shutdown && (state != hubloov1.SessionState_SESSION_STATE_WORKING || lr.inTurn) {
		// While the service stops, only a turn that begins is recorded: the turn the stop interrupts
		// is not over. The session stays as it was for Resume: at work, for the agent to go on with
		// its turn, or waiting with the questions the stop drops, for the user to be told they are
		// lost.
		return nil
	}
	starts := state == hubloov1.SessionState_SESSION_STATE_WORKING && !lr.inTurn
	if starts {
		lr.inTurn = true
	}
	sess, err := s.change(ctx, lr.userID, lr.sessionID, "", func(sess *hubloov1.Session) bool {
		changed := false
		// The summary of a completion speaks of the turn it was given in: a new turn drops it,
		// unless the agent already completed the session in this turn, ahead of its start. The
		// completion is recorded before its summary is written, so asking within the unit of work
		// that reads the summary never drops one of this turn.
		if starts && sess.GetSummary() != "" && !s.completions.pending(lr.sessionID) {
			sess.Summary, changed = "", true
		}
		// A card that asks keeps its session waiting for the user, whatever the agent reports while
		// its tool waits. The waits are read in the unit of work: a card opens before its own unit
		// of work and closes before the one that ends it, so either orders with this one.
		reported := state
		if reported == hubloov1.SessionState_SESSION_STATE_WORKING && s.cardsWait(lr.sessionID) {
			reported = hubloov1.SessionState_SESSION_STATE_WAITING
		}
		next := nextState(sess.GetState(), reported)
		if next == sess.GetState() {
			return changed
		}
		sess.State = next
		return true
	})
	if err != nil {
		return err
	}
	rested := int64(-1)
	if !busy(sess) && !s.cardsWait(lr.sessionID) {
		rested = lr.applied.Load()
	}
	lr.rested.Store(rested)
	// The run decides here, in the order of its updates, that its agent is idle with nothing left in
	// its queue; a message given afterwards cancels the restart.
	if s.restartDue(lr, sess) {
		s.restartLater(lr, lr.sends.Load())
	}
	return nil
}

// restartDue tells whether the agent of a run, whose session is now sess, is idle with an effort
// waiting for it: no question nor card waits for the user, and nothing is left in its queue.
func (s *service) restartDue(lr *liveRun, sess *hubloov1.Session) bool {
	return sess.GetEffortPending() && !busy(sess) && !s.cardsWait(lr.sessionID) && len(lr.queued) == 0 && lr.settled()
}

// turnEnded names the session its agent left untitled, and marks done the session whose agent
// completed it during the turn that ends, now that the agent said all it had to say.
func (s *service) turnEnded(ctx context.Context, lr *liveRun, ended executor.TurnEnded) error {
	lr.inTurn = false
	if err := s.nameUntitled(ctx, lr); err != nil {
		lr.log.Warn().Err(err).Msg("name the session after its first message")
	}
	if completed := s.completions.take(lr.sessionID); !completed || ended.Error {
		return nil
	}
	_, err := s.change(ctx, lr.userID, lr.sessionID, "", func(sess *hubloov1.Session) bool {
		if sess.GetState() == hubloov1.SessionState_SESSION_STATE_DONE {
			return false
		}
		sess.State = hubloov1.SessionState_SESSION_STATE_DONE
		return true
	})
	return err
}

// restartLater starts the agent of a session again away from the loop of its run, which its stop
// waits for.
func (s *service) restartLater(lr *liveRun, sends int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closing {
		return
	}
	s.loops.Go(func() {
		err := s.restart(context.Background(), lr.userID, lr.sessionID, &restartGuard{run: lr, sends: sends})
		if err != nil && !errors.Is(err, ErrShuttingDown) {
			lr.log.Warn().Err(err).Msg("start the agent again with its new effort")
		}
	})
}

// restartGuard is what a restart for a pending effort checks under the lock of the session: the
// run that decided it still runs, and was given no message since.
type restartGuard struct {
	run   *liveRun
	sends int64
}

// mode records the permission mode the agent now runs in, which it may change by itself, as when
// it leaves plan mode.
func (s *service) mode(ctx context.Context, lr *liveRun, mode string) error {
	_, err := s.change(ctx, lr.userID, lr.sessionID, "", func(sess *hubloov1.Session) bool {
		if sess.GetSettings().GetPermissionMode() == mode {
			return false
		}
		if sess.Settings == nil {
			sess.Settings = &hubloov1.SessionSettings{}
		}
		sess.Settings.PermissionMode = mode
		return true
	})
	return err
}

// nextState is the state a session goes to when its agent says it is in reported. A session the
// agent completed stays done when its turn ends, and opens again once the agent works.
func nextState(current, reported hubloov1.SessionState) hubloov1.SessionState {
	if current == hubloov1.SessionState_SESSION_STATE_DONE && reported == hubloov1.SessionState_SESSION_STATE_WAITING {
		return current
	}
	return reported
}

func (s *service) permissionPending(ctx context.Context, lr *liveRun, request *hubloov1.PermissionRequest) error {
	lr.pending = append(lr.pending, request)
	return s.journal.run(ctx, lr.userID, func(w *work) error {
		sess, err := w.get(lr.sessionID)
		if err != nil {
			return err
		}
		// The agent waits for the answers: the session says so in the same event, before the agent
		// does.
		sess.PendingPermissions = clonePending(lr.pending)
		sess.State = nextState(sess.GetState(), hubloov1.SessionState_SESSION_STATE_WAITING)
		return w.updateWritten(sess)
	})
}

func (s *service) permissionResolved(ctx context.Context, lr *liveRun, request *hubloov1.PermissionRequest) error {
	for i, p := range lr.pending {
		if p.GetRequestId() == request.GetRequestId() {
			lr.pending = append(lr.pending[:i], lr.pending[i+1:]...)
			break
		}
	}
	s.mu.Lock()
	shutdown := lr.stop == stopShutdown
	s.mu.Unlock()
	if shutdown {
		// The agent drops its questions because the service stops: the session keeps them, for
		// Resume to tell the user they are lost.
		return nil
	}
	_, err := s.change(ctx, lr.userID, lr.sessionID, "", func(sess *hubloov1.Session) bool {
		if samePending(sess.GetPendingPermissions(), lr.pending) {
			return false
		}
		sess.PendingPermissions = clonePending(lr.pending)
		return true
	})
	return err
}

// clonePending copies the questions a run waits for, nil for none.
func clonePending(pending []*hubloov1.PermissionRequest) []*hubloov1.PermissionRequest {
	if len(pending) == 0 {
		return nil
	}
	out := make([]*hubloov1.PermissionRequest, 0, len(pending))
	for _, p := range pending {
		out = append(out, proto.CloneOf(p))
	}
	return out
}

// samePending tells whether two lists of questions are the same, in the same order.
func samePending(a, b []*hubloov1.PermissionRequest) bool {
	return slices.EqualFunc(a, b, func(x, y *hubloov1.PermissionRequest) bool { return proto.Equal(x, y) })
}

// exited forgets a run that ended and leaves its session as the reason of its end says: waiting
// for the user after a stop, whatever the agent said of its end, failed after a failure, and
// interrupted then started again when it was lost.
func (s *service) exited(ctx context.Context, lr *liveRun, exited executor.Exited) {
	s.mu.Lock()
	delete(s.runs, lr.sessionID)
	s.exiting[lr.sessionID] = true
	// Read under mu, so that undrop either finds the end dropped or the end kept.
	dropped := lr.deleted.Load()
	lr.endDropped = dropped
	stop := lr.stop
	attempts := s.resumes[lr.sessionID]
	closing := s.closing
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		delete(s.exiting, lr.sessionID)
		delete(s.stopped, lr.sessionID)
	}()
	log := lr.log.With().Str("reason", exited.Reason).Logger()
	if exited.FailedWhileStopping || exited.Reason == executor.ExitFailed && stop != stopNone {
		// Only that it failed is logged, as for any failure: what failed may quote the conversation.
		log.Warn().Str("code", CodeAgentFailed).Msg("agent failed while it stopped")
	}
	if stop == stopShutdown {
		log.Info().Msg("agent stopped with the service")
		return
	}
	if dropped {
		log.Info().Msg("agent of a deleted session ended")
		return
	}
	lost := exited.Reason == executor.ExitLost && stop == stopNone
	if lost {
		log = log.With().Str("error", truncate(exited.Error, maxLoggedError)).Logger()
	}
	// An agent that dies idle, its session waiting, done or failed, is only forgotten: the next
	// message starts one again. Only an agent at work is started again at once.
	if lost && !s.working(ctx, lr) {
		log.Warn().Msg("idle agent lost")
		lost = false
	}
	switch {
	// A stop the service asked for ends as stopped, even when the agent fails on its way out.
	case exited.Reason == executor.ExitFailed && stop == stopNone:
		// What failed comes from the agent, as the text of an error result, and may quote the
		// conversation: only that it failed is logged.
		failure := runFailure(exited)
		log.Warn().Str("code", failure.GetCode()).Msg("agent failed")
		s.fail(ctx, lr.userID, lr.sessionID, failure, nil)
	case lost && attempts >= MaxResumes:
		log.Warn().Int("attempts", attempts).Msg("agent lost too many times")
		s.fail(ctx, lr.userID, lr.sessionID, &hubloov1.SessionFailure{
			Kind: hubloov1.NoticeKind_NOTICE_KIND_LOST, Code: CodeAgentLost,
		}, nil)
	case lost && !closing:
		log.Warn().Int("attempts", attempts).Msg("agent lost, starting it again")
		s.mu.Lock()
		s.resumes[lr.sessionID] = attempts + 1
		s.mu.Unlock()
		s.setState(ctx, lr, hubloov1.SessionState_SESSION_STATE_INTERRUPTED)
		s.resume(ctx, lr.userID, lr.sessionID, hubloov1.NoticeKind_NOTICE_KIND_RESUMED_AFTER_CRASH, lr.inTurn || lr.cut.Load())
	default:
		log.Info().Msg("agent ended")
		if _, err := s.change(ctx, lr.userID, lr.sessionID, "", settle); err != nil {
			log.Error().Err(err).Msg("record that the agent ended")
		}
		// An agent that ends while the service stops leaves what it never took for the next.
		if !closing {
			if err := s.settleGiven(ctx, lr.userID, lr.sessionID); err != nil {
				log.Error().Err(err).Msg("record that the agent is done with its messages")
			}
		}
	}
}

// working tells whether the session of a run has its agent in a turn, as its last state says.
func (s *service) working(ctx context.Context, lr *liveRun) bool {
	sess, err := s.sessions.Get(ctx, lr.userID, lr.sessionID)
	if err != nil {
		lr.log.Error().Err(err).Msg("read the session of a lost agent")
		return false
	}
	return busy(sess)
}

// setState records the state of a session whose agent ended, which waits for no answer any more.
func (s *service) setState(ctx context.Context, lr *liveRun, state hubloov1.SessionState) {
	if _, err := s.change(ctx, lr.userID, lr.sessionID, "", func(sess *hubloov1.Session) bool {
		sess.State = state
		sess.PendingPermissions = nil
		return true
	}); err != nil {
		lr.log.Error().Err(err).Msg("record the state of the session")
	}
}

// runFailure says why an agent failed: the conversation it was to resume missing, or anything
// else.
func runFailure(exited executor.Exited) *hubloov1.SessionFailure {
	if errors.Is(exited.Cause, executor.ErrConversationNotFound) {
		return startFailure(exited.Cause)
	}
	return &hubloov1.SessionFailure{Kind: hubloov1.NoticeKind_NOTICE_KIND_FAILED, Code: CodeAgentFailed}
}

// startFailure says why an agent could not start: claude missing or too old, the conversation to
// resume missing, or anything else.
func startFailure(err error) *hubloov1.SessionFailure {
	switch {
	case errors.Is(err, executor.ErrConversationNotFound):
		return &hubloov1.SessionFailure{
			Kind: hubloov1.NoticeKind_NOTICE_KIND_CONVERSATION_NOT_FOUND, Code: executor.ErrConversationNotFound.Error(),
		}
	case errors.Is(err, compat.ErrClaudeNotFound):
		return &hubloov1.SessionFailure{Kind: hubloov1.NoticeKind_NOTICE_KIND_CLAUDE_NOT_FOUND, Code: compat.ErrClaudeNotFound.Error()}
	case errors.Is(err, compat.ErrClaudeTooOld):
		return &hubloov1.SessionFailure{Kind: hubloov1.NoticeKind_NOTICE_KIND_CLAUDE_TOO_OLD, Code: compat.ErrClaudeTooOld.Error()}
	case errors.Is(err, ErrWorksiteUnavailable):
		return &hubloov1.SessionFailure{
			Kind: hubloov1.NoticeKind_NOTICE_KIND_WORKSITE_UNAVAILABLE, Code: ErrWorksiteUnavailable.Error(),
		}
	default:
		return &hubloov1.SessionFailure{Kind: hubloov1.NoticeKind_NOTICE_KIND_START_FAILED, Code: CodeStartFailed}
	}
}

// fail records that a session failed and why, and says so in its conversation with a notice of the
// same kind, in one unit of work; first, the message the agent was to take, comes before it. It
// tells whether that unit of work committed: when it did not, first is kept nowhere.
func (s *service) fail(
	ctx context.Context, userID, sessionID string, failure *hubloov1.SessionFailure, first *hubloov1.UserMessage,
) bool {
	s.forgetResumes(sessionID)
	notice := &hubloov1.Notice{Kind: failure.GetKind(), Code: failure.GetCode()}
	given, err := s.untakenItems(ctx, userID, sessionID)
	if err != nil {
		s.log.Error().Err(err).Str("session_id", sessionID).Msg("read the messages the failed agent was given")
	}
	err = s.journal.run(ctx, userID, func(w *work) error {
		sess, err := w.get(sessionID)
		if err != nil {
			return err
		}
		if first != nil {
			if err := w.message(sessionID, first); err != nil {
				return err
			}
		}
		if err := w.notice(sessionID, notice); err != nil {
			return err
		}
		// The user sends again what the failed agent never took.
		if err := w.settleGiven(given); err != nil {
			return err
		}
		sess.State = hubloov1.SessionState_SESSION_STATE_FAILED
		sess.Failure = failure
		sess.PendingPermissions = nil
		return w.update(sess)
	})
	if err != nil {
		s.log.Error().Err(err).Str("session_id", sessionID).Msg("record that the session failed")
		return false
	}
	return true
}

// keep adds a message of the user the agent never got to the conversation, for the user to see.
func (s *service) keep(ctx context.Context, userID, sessionID string, message *hubloov1.UserMessage) {
	if err := s.journal.run(ctx, userID, func(w *work) error {
		return w.message(sessionID, message)
	}); err != nil {
		s.log.Error().Err(err).Str("session_id", sessionID).Msg("keep a message the agent never got")
	}
}

// truncate cuts text to at most n bytes.
func truncate(text string, n int) string {
	if len(text) <= n {
		return text
	}
	return text[:n]
}

// resume starts again the agent of an interrupted session where its session stood, says so in its
// conversation with a notice of kind, and gives it again the messages the agent that died never
// took: those it was given but never said it took, then those that waited in its queue. When cut,
// the agent stopped in the middle of a turn, which the agent started again goes on with, as the
// notice then says, unless it is given again a message the agent before it never took. A session
// whose agent the user stopped meanwhile is left waiting.
func (s *service) resume(ctx context.Context, userID, sessionID string, kind hubloov1.NoticeKind, cut bool) {
	log := s.log.With().Str("session_id", sessionID).Logger()
	unlock := s.starting.lock(sessionID)
	defer unlock()
	s.mu.Lock()
	stopped, running, closing := s.stopped[sessionID], s.runs[sessionID] != nil, s.closing
	delete(s.stopped, sessionID)
	s.mu.Unlock()
	if running || closing {
		return
	}
	if stopped {
		if _, err := s.change(ctx, userID, sessionID, "", settle); err != nil {
			log.Error().Err(err).Msg("leave a stopped session waiting")
		}
		return
	}
	s.startWithQueue(ctx, userID, sessionID, &hubloov1.Notice{Kind: kind}, cut)
}

// startWithQueue starts the agent of a session and gives it the messages an agent that is gone
// never took: those it was given but never said it took, then those queued; an agent that already
// runs is given only those queued, the others being its own. Once it started, the conversation says
// so with notice, when not nil, before anything the agent says. When cut, the agent that is gone
// stopped in the middle of a turn: the agent started is asked to go on with it before the messages
// queued, and the notice says so, unless it is given again a message the agent before it never
// took, which opens a turn of its own, or it cannot go on with a turn. A start the stop of the
// service cuts short leaves the messages queued, for the next start to give them. An agent that
// cannot start fails the session, and its messages are kept in the conversation for the user. The
// caller holds the lock of the session.
func (s *service) startWithQueue(ctx context.Context, userID, sessionID string, notice *hubloov1.Notice, cut bool) {
	log := s.log.With().Str("session_id", sessionID).Logger()
	// What is written once the agent started or failed is written whatever the context of the
	// start: the messages taken out of the queue would be lost otherwise.
	written := context.WithoutCancel(ctx)
	var queued []*hubloov1.UserMessage
	// continuer goes on with the cut turn, nil when the agent started does not.
	var continuer executor.Continuer
	take := func(notice *hubloov1.Notice, given bool) {
		ids, err := s.untakenItems(written, userID, sessionID)
		if err != nil {
			log.Error().Err(err).Msg("read the queued messages for the agent started again")
			return
		}
		regiven := false
		if err := s.journal.run(written, userID, func(w *work) error {
			untaken, waiting, err := w.withdrawUntaken(ids, given)
			if err != nil {
				return err
			}
			queued = slices.Concat(untaken, waiting)
			regiven = len(untaken) > 0
			switch {
			case notice == nil:
				return nil
			case continuer != nil && !regiven:
				return w.notice(sessionID, continuedNotice(notice))
			default:
				return w.notice(sessionID, notice)
			}
		}); err != nil {
			queued = nil
			log.Error().Err(err).Msg("take the queued messages for the agent started again")
		}
		// A message the agent before never took, given again, opens a turn of its own, in which the
		// agent reads the turn that was cut.
		if regiven {
			continuer = nil
		}
	}
	lr := s.run(sessionID)
	var err error
	if lr != nil {
		take(nil, false)
	} else {
		lr, err = s.start(ctx, userID, sessionID, nil, func(started *liveRun) {
			if cut {
				continuer, _ = started.run.(executor.Continuer)
			}
			take(notice, true)
			started.cut.Store(continuer != nil)
		})
	}
	s.mu.Lock()
	closing := s.closing
	s.mu.Unlock()
	if err != nil && (closing || errors.Is(err, ErrShuttingDown)) {
		return
	}
	if err != nil {
		take(nil, false)
	} else if continuer != nil {
		// The agent goes on with its turn before it takes the messages that waited behind it. One
		// that cannot is lost to the run, whose end starts an agent again to go on with it.
		if err := continuer.Continue(written); err != nil {
			log.Warn().Err(err).Msg("ask the agent started again to go on with its turn")
		}
	}
	s.giveQueued(written, userID, sessionID, lr, err, queued)
}

// continuedNotices are the notices of an agent started again that goes on with the turn it was
// in, by the kind of the notice of one that does not. Their text is the line of an app that does
// not know their kind.
var continuedNotices = map[hubloov1.NoticeKind]*hubloov1.Notice{
	hubloov1.NoticeKind_NOTICE_KIND_RESUMED_AFTER_CRASH: {
		Kind: hubloov1.NoticeKind_NOTICE_KIND_CONTINUED_AFTER_CRASH,
		Text: "The agent stopped unexpectedly and was restarted: it picks up its turn where it left off.",
	},
	hubloov1.NoticeKind_NOTICE_KIND_RESUMED_AFTER_RESTART: {
		Kind: hubloov1.NoticeKind_NOTICE_KIND_CONTINUED_AFTER_RESTART,
		Text: "The service restarted while the agent was working: the agent was restarted and picks up its turn where it left off.",
	},
}

// continuedNotice returns the notice of an agent started again that goes on with its turn, where
// notice is the one of an agent that does not.
func continuedNotice(notice *hubloov1.Notice) *hubloov1.Notice {
	if continued, ok := continuedNotices[notice.GetKind()]; ok {
		return proto.CloneOf(continued)
	}
	return notice
}

// giveQueued gives lr the messages that waited in the queue of an agent that is gone; err is the
// error of starting lr. A message the agent cannot take is kept in the conversation for the user.
// The images of a message go again as their previews: the service never keeps the images
// themselves, which only the conversation of the agent that took them holds.
func (s *service) giveQueued(
	ctx context.Context, userID, sessionID string, lr *liveRun, err error, queued []*hubloov1.UserMessage,
) {
	ctx = context.WithoutCancel(ctx)
	log := s.log.With().Str("session_id", sessionID).Logger()
	if err != nil {
		log.Error().Err(err).Msg("start the agent again")
		for _, m := range queued {
			s.keep(ctx, userID, sessionID, m)
		}
		return
	}
	for _, m := range queued {
		if ref := m.GetCardAction(); ref != nil {
			lr.act(m.GetClientMessageId(), ref)
		}
		lr.sign(m)
		if err := lr.giveAgain(ctx, m.GetClientMessageId(), m.GetText(), fromPreviews(m.GetImages())); err != nil {
			log.Warn().Err(err).Msg("give a queued message to the agent started again")
			s.keep(ctx, userID, sessionID, m)
		}
	}
}

// PruneInterval is how often the old commands and menus are pruned while the service runs.
const PruneInterval = 24 * time.Hour

// prunePeriodically prunes the commands and the menus of every user each PruneInterval, until
// Shutdown.
func (s *service) prunePeriodically() {
	ticks, stopTicks := s.every(PruneInterval)
	ctx, cancel := context.WithCancel(context.Background())
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closing || s.stopPruning != nil {
		cancel()
		stopTicks()
		return
	}
	s.stopPruning = func() {
		cancel()
		stopTicks()
	}
	s.loops.Go(func() {
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticks:
				users, err := s.users.List(ctx)
				if err != nil {
					s.log.Error().Err(err).Msg("list the users to prune their commands")
					continue
				}
				for _, u := range users {
					s.prune(ctx, u.ID)
				}
			}
		}
	})
}

// every ticks every d until the function it returns is called.
func every(d time.Duration) (<-chan time.Time, func()) {
	ticker := time.NewTicker(d)
	return ticker.C, ticker.Stop
}

// CommandRetention is how long a command is remembered: an app sends a command again within
// seconds or minutes, never days later.
const CommandRetention = 7 * 24 * time.Hour

// prune forgets the commands of a user older than CommandRetention, and the menus not refreshed
// for MenuRetention.
func (s *service) prune(ctx context.Context, userID string) {
	err := s.journal.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		_, err := tx.Commands().Prune(ctx, userID, s.now().Add(-CommandRetention))
		return err //nolint:wrapcheck // logged below
	})
	if err != nil {
		s.log.Error().Err(err).Msg("prune the commands")
	}
	if _, err := s.menus.prune(ctx, userID, s.now().Add(-MenuRetention)); err != nil {
		s.log.Error().Err(err).Msg("prune the menus")
	}
}

// active tells whether a session in state has an agent at work.
func active(state hubloov1.SessionState) bool {
	return state == hubloov1.SessionState_SESSION_STATE_STARTING ||
		state == hubloov1.SessionState_SESSION_STATE_WORKING ||
		state == hubloov1.SessionState_SESSION_STATE_INTERRUPTED
}

// Shutdown stops every agent with the service and waits for their last updates, for the background
// work of Resume and for the work left behind the answers, which it cancels.
func (s *service) Shutdown(ctx context.Context) error {
	s.mu.Lock()
	s.closing = true
	// The cards that wait stay so as their tools stop, for Resume to find them lost.
	s.waits.Abandon()
	s.stopBackground()
	if s.stopPruning != nil {
		s.stopPruning()
		s.stopPruning = func() {}
	}
	runs := make([]*liveRun, 0, len(s.runs))
	for _, lr := range s.runs {
		lr.stop = stopShutdown
		runs = append(runs, lr)
	}
	s.mu.Unlock()
	// The agents stop together: each may take the grace period of its runner.
	errs := make([]error, len(runs))
	var stopping sync.WaitGroup
	for i, lr := range runs {
		stopping.Go(func() {
			if err := lr.run.Stop(ctx); err != nil {
				errs[i] = fmt.Errorf("stop the agent of %s: %w", lr.sessionID, err)
			}
		})
	}
	stopping.Wait()
	done := make(chan struct{})
	go func() {
		s.background.Wait()
		s.behind.Wait()
		s.refreshes.Wait()
		s.loops.Wait()
		close(done)
	}()
	select {
	case <-done:
	case <-ctx.Done():
		errs = append(errs, fmt.Errorf("wait for the agents to stop: %w", ctx.Err()))
	}
	return errors.Join(errs...)
}
