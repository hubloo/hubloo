package sessionservice

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"sync"
	"time"

	"golang.org/x/sync/singleflight"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/workspace"
)

var (
	// ErrUnsupported is returned when the agent of a session cannot do what is asked.
	ErrUnsupported = errors.New("EXECUTOR_UNSUPPORTED")
	// ErrArchived is returned for what needs the agent of an archived session, which runs none.
	ErrArchived = errors.New("SESSION_ARCHIVED")
)

// probeStop bounds the stop of an agent started only to answer a question.
const probeStop = 10 * time.Second

// unarchived refuses a session that is archived, or not found.
func (s *service) unarchived(ctx context.Context, userID, sessionID string) error {
	sess, err := s.sessions.Get(ctx, userID, sessionID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if sess.GetArchived() {
		return ErrArchived
	}
	return nil
}

// asking returns the agent of a session as the capability C, to answer a question about it
// without ever touching the session: the agent that runs for it, or, when none does, an agent
// started aside for the question, resuming resume when not empty, which done stops. The session,
// its state and its failure stay as they are whatever happens. An archived session answers what
// does not need its conversation, such as its models and commands: its composer still sends, which
// takes it out of the archive.
func asking[C any](ctx context.Context, s *service, userID, sessionID, resume string) (C, func(), error) {
	var none C
	noop := func() {}
	sess, err := s.sessions.Get(ctx, userID, sessionID)
	if err != nil {
		return none, noop, err //nolint:wrapcheck // the error of the repository
	}
	if resume != "" && sess.GetArchived() {
		return none, noop, ErrArchived
	}
	if lr := s.run(sessionID); lr != nil {
		c, ok := lr.run.(C)
		if !ok {
			return none, noop, ErrUnsupported
		}
		return c, noop, nil
	}
	run, err := s.probe(ctx, userID, sess, resume)
	if err != nil {
		return none, noop, err
	}
	done := func() { s.stopProbe(ctx, run, sessionID) }
	c, ok := run.(C)
	if !ok {
		done()
		return none, noop, ErrUnsupported
	}
	return c, done, nil
}

// stopProbe stops an agent started aside for a session, ctx done or not.
func (s *service) stopProbe(ctx context.Context, run executor.Run, sessionID string) {
	stopCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), probeStop)
	defer cancel()
	if err := run.Stop(stopCtx); err != nil {
		s.log.Warn().Err(err).Str("session_id", sessionID).Msg("stop an agent started to answer a question")
	}
}

// probe starts an agent aside for a session, given no message and kept out of its runs: its
// updates are drained, never applied.
func (s *service) probe(ctx context.Context, userID string, sess *hubloov1.Session, resume string) (executor.Run, error) {
	s.mu.Lock()
	closing := s.closing
	s.mu.Unlock()
	if closing {
		return nil, ErrShuttingDown
	}
	exec, err := s.executors.Get(sess.GetKind())
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrUnavailable, err)
	}
	run, err := exec.Start(ctx, executor.Spec{
		UserID: userID, SessionID: sess.GetId(), Cwd: s.folder(userID, sess), Resume: resume,
		Settings: ExecutorSettings(sess.GetSettings()), TaskID: sess.GetTaskId(), TaskRole: sess.GetTaskRole(), Aside: true,
	})
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrUnavailable, err)
	}
	s.loops.Go(func() {
		for range run.Updates() { //nolint:revive // drained on purpose
		}
	})
	return run, nil
}

// agentError says what an error of the agent means to the app: a refusal of the agent is its own,
// anything else means the agent cannot answer.
func agentError(err error, doing string) error {
	if errors.Is(err, executor.ErrRefused) {
		return fmt.Errorf("%s: %w", doing, err)
	}
	return fmt.Errorf("%s: %w: %w", doing, ErrUnavailable, err)
}

func (s *service) ListModels(ctx context.Context, userID string, req *hubloov1.ListModelsRequest) (*hubloov1.ListModelsResponse, error) {
	return answerMenu(ctx, s, userID, req.GetSessionId(), menuModels, func(m menus) (*hubloov1.ListModelsResponse, error) {
		return m.models, m.modelsErr
	})
}

func (s *service) ListCommands(ctx context.Context, userID string, req *hubloov1.ListCommandsRequest) (*hubloov1.ListCommandsResponse, error) {
	return answerMenu(ctx, s, userID, req.GetSessionId(), menuCommands, func(m menus) (*hubloov1.ListCommandsResponse, error) {
		return m.commands, m.commandsErr
	})
}

// The names of the menus, in their keys.
const (
	menuModels   = "models"
	menuCommands = "commands"
)

// menuRefreshTimeout bounds a refresh of the menus, which may start an agent aside and which the
// requests waiting for it share: none of them bounds it alone.
const menuRefreshTimeout = 2 * time.Minute

// menus are the menus an agent gave, each with the error that kept it from giving it.
type menus struct {
	models      *hubloov1.ListModelsResponse
	modelsErr   error
	commands    *hubloov1.ListCommandsResponse
	commandsErr error
}

// listMenus asks run for the menus wanted, together.
func listMenus(ctx context.Context, run executor.Run, models, commands bool) menus {
	var m menus
	var asking sync.WaitGroup
	if models {
		asking.Go(func() {
			lister, ok := run.(executor.ModelLister)
			if !ok {
				m.modelsErr = ErrUnsupported
				return
			}
			got, err := lister.Models(ctx)
			if err != nil {
				m.modelsErr = agentError(err, "list the models")
				return
			}
			m.models = got
		})
	}
	if commands {
		asking.Go(func() {
			lister, ok := run.(executor.CommandLister)
			if !ok {
				m.commandsErr = ErrUnsupported
				return
			}
			got, err := lister.Commands(ctx)
			if err != nil {
				m.commandsErr = agentError(err, "list the commands")
				return
			}
			m.commands = &hubloov1.ListCommandsResponse{Commands: got}
		})
	}
	asking.Wait()
	return m
}

// answerMenu answers the menu name of a session, which pick takes out of the menus of its agent. The
// menu kept for the same agent, folder and settings answers at once, however old, and is refreshed
// in the background: by the agent that runs for the session, on every request, since asking it
// costs no start; else by an agent started aside, once the menu is stale. Only a menu never kept
// waits for its refresh. A refresh gives every menu at once, and the requests that come meanwhile
// share it rather than start their own.
func answerMenu[R proto.Message](
	ctx context.Context, s *service, userID, sessionID, name string, pick func(menus) (R, error),
) (R, error) {
	var none R
	// An archived session answers its menus too: they need no conversation (see asking).
	sess, err := s.sessions.Get(ctx, userID, sessionID)
	if err != nil {
		return none, err //nolint:wrapcheck // the error of the repository
	}
	key, keyed := s.menuKey(ctx, userID, name, sess)
	if !keyed {
		return unkeyedMenu(ctx, s, userID, sess, name, pick)
	}
	lr := s.run(sessionID)
	if kept, refreshed, ok := s.menus.get(ctx, key); ok {
		fresh := s.fresh(refreshed)
		if lr != nil || !fresh {
			s.refreshMenus(userID, sess, key, lr, false)
		}
		return shown(kept.(R), fresh, lr, sess), nil //nolint:forcetypeassert // the key names the menu, hence its type
	}
	select {
	case result := <-s.refreshMenus(userID, sess, key, lr, true):
		if result.Err != nil {
			return none, result.Err
		}
		got, err := pick(result.Val.(menus)) //nolint:forcetypeassert // fetchMenus gives menus
		if err != nil {
			return none, err
		}
		return shown(proto.CloneOf(got), true, lr, sess), nil
	case <-ctx.Done():
		return none, fmt.Errorf("wait for the menus: %w", ctx.Err())
	}
}

// shown is a menu as the session is shown it, the menu of the models telling what of the defaults
// and of the agent of the session is to show (see shownModels).
func shown[R proto.Message](menu R, fresh bool, lr *liveRun, sess *hubloov1.Session) R {
	if models, ok := any(menu).(*hubloov1.ListModelsResponse); ok {
		shownModels(models, fresh, lr, sess)
	}
	return menu
}

// fresh tells whether a menu an agent gave at refreshed is served without asking an agent again.
func (s *service) fresh(refreshed time.Time) bool {
	return s.now().Before(refreshed.Add(menuStaleAfter))
}

// unkeyedMenu answers a menu that cannot be kept, since the agent it would come from cannot be
// told: the agent that runs answers, else one started aside for this request alone.
func unkeyedMenu[R proto.Message](
	ctx context.Context, s *service, userID string, sess *hubloov1.Session, name string, pick func(menus) (R, error),
) (R, error) {
	if lr := s.run(sess.GetId()); lr != nil {
		return pick(listMenus(ctx, lr.run, name == menuModels, name == menuCommands))
	}
	release, err := s.acquireProbeSlot(ctx, true)
	if err != nil {
		var none R
		return none, err
	}
	defer release()
	run, err := s.probe(ctx, userID, unnamed(sess), "")
	if err != nil {
		var none R
		return none, err
	}
	defer s.stopProbe(ctx, run, sess.GetId())
	return pick(listMenus(ctx, run, name == menuModels, name == menuCommands))
}

// refreshMenus asks for every menu of the agent of a session, kept under key, and delivers them
// on the channel it returns, which a refresh in the background leaves unread. lr is the agent the
// request found running, nil for none; waited tells that the request waits for the menus, which
// gives it a slot no background refresh takes. The requests for the same agent, folder and
// settings share the refresh under way. A refresh runs within the life of the service, not of the
// request that started it: Shutdown cancels the refreshes and waits for them, and once it has
// begun none starts.
func (s *service) refreshMenus(
	userID string, sess *hubloov1.Session, key menuKey, lr *liveRun, waited bool,
) <-chan singleflight.Result {
	out := make(chan singleflight.Result, 1)
	s.mu.Lock()
	if s.closing {
		s.mu.Unlock()
		out <- singleflight.Result{Err: ErrShuttingDown}
		return out
	}
	s.refreshes.Add(1)
	s.mu.Unlock()
	key.menu = ""
	shared := s.menuProbes.DoChan(key.String(), func() (any, error) {
		refreshCtx, cancel := context.WithTimeout(s.backgroundCtx, menuRefreshTimeout)
		defer cancel()
		m, err := s.fetchMenus(refreshCtx, userID, sess, key, lr, waited)
		if err != nil {
			s.log.Warn().Err(err).Str("session_id", sess.GetId()).Msg("refresh the menus")
		}
		return m, err
	})
	go func() {
		defer s.refreshes.Done()
		out <- <-shared
	}()
	return out
}

// fetchMenus asks lr, the agent the request found running, for every menu, or an agent started
// aside when none ran, and keeps those it gives under key. Without an agent running, or with one
// that stopped since, the menus kept fresh answer, rather than start an agent for nothing: a
// refresh that ended between the request finding no menu and asking for this one kept them.
func (s *service) fetchMenus(
	ctx context.Context, userID string, sess *hubloov1.Session, key menuKey, lr *liveRun, waited bool,
) (menus, error) {
	if lr == nil || s.run(sess.GetId()) != lr {
		if kept, ok := s.freshMenus(ctx, key); ok {
			return kept, nil
		}
		lr = nil
	}
	var run executor.Run
	if lr == nil {
		release, err := s.acquireProbeSlot(ctx, waited)
		if err != nil {
			return menus{}, err
		}
		defer release()
		probe, err := s.probe(ctx, userID, unnamed(sess), "")
		if err != nil {
			return menus{}, err
		}
		defer s.stopProbe(ctx, probe, sess.GetId())
		run = probe
	} else {
		run = lr.run
	}
	m := listMenus(ctx, run, true, true)
	now := s.now()
	if m.modelsErr == nil {
		key.menu = menuModels
		if lr != nil {
			lr.keepRunning(m.models)
		}
		stamp := now
		if lr != nil {
			// An agent aside runs no model of its own: what it tells, it tells of the machine.
			m.models, stamp = s.withKeptDefaults(ctx, key, m.models, now)
		}
		m.models.RunningEffort = ""
		s.menus.put(ctx, key, m.models, stamp)
	}
	if m.commandsErr == nil {
		key.menu = menuCommands
		s.menus.put(ctx, key, m.commands, now)
	}
	return m, nil
}

// unnamed returns a session as an agent started aside for its menus sees it: without its model and
// its effort, so that what the agent applies is the default of the machine, which the menu of the
// models tells. The menus depend on neither.
func unnamed(sess *hubloov1.Session) *hubloov1.Session {
	out := proto.CloneOf(sess)
	if out.GetSettings() != nil {
		out.Settings.Model, out.Settings.Effort = "", ""
	}
	return out
}

// withKeptDefaults fills what the agent of a session could not tell of the defaults of the models
// of key, an agent that runs a model or an effort it was given, with those kept while fresh; and
// returns when the menu it gives was refreshed. Only an agent that tells the defaults refreshes
// the menu: the menu of one that cannot keeps the time the defaults kept were told, or none, so
// that an agent that runs a model of its own never keeps defaults fresh that the settings of the
// machine may have changed since, and the next request asks an agent aside.
func (s *service) withKeptDefaults(
	ctx context.Context, key menuKey, models *hubloov1.ListModelsResponse, now time.Time,
) (*hubloov1.ListModelsResponse, time.Time) {
	if models.GetDefaultModel() != "" && models.GetDefaultEffort() != "" {
		return models, now
	}
	kept, refreshed, ok := s.menus.get(ctx, key)
	if !ok {
		return models, time.Time{}
	}
	if !s.fresh(refreshed) {
		return models, refreshed
	}
	keptModels, _ := kept.(*hubloov1.ListModelsResponse) //nolint:errcheck // the key names the menu
	out := proto.CloneOf(models)
	out.DefaultModel = cmp.Or(out.GetDefaultModel(), keptModels.GetDefaultModel())
	out.DefaultEffort = cmp.Or(out.GetDefaultEffort(), keptModels.GetDefaultEffort())
	return out, refreshed
}

// freshMenus returns the menus kept under key when every one of them is fresh.
func (s *service) freshMenus(ctx context.Context, key menuKey) (menus, bool) {
	key.menu = menuModels
	models, modelsAt, ok := s.menus.get(ctx, key)
	if !ok || !s.fresh(modelsAt) {
		return menus{}, false
	}
	key.menu = menuCommands
	commands, commandsAt, ok := s.menus.get(ctx, key)
	if !ok || !s.fresh(commandsAt) {
		return menus{}, false
	}
	//nolint:forcetypeassert // the key names the menu, hence its type
	return menus{models: models.(*hubloov1.ListModelsResponse), commands: commands.(*hubloov1.ListCommandsResponse)}, true
}

// MaxMenuProbes is how many agents may run aside for the menus at once: opening many stale
// sessions in as many folders queues their refreshes rather than start an agent for each. One of
// them is kept for the requests that wait for a menu never kept, which never queue behind the
// refreshes in the background.
const MaxMenuProbes = 2

// acquireProbeSlot waits for one of the MaxMenuProbes slots of the agents aside for the menus, or
// for ctx, and returns the function that gives it back. A refresh in the background takes one of
// the slots left once one is kept for the requests that wait.
func (s *service) acquireProbeSlot(ctx context.Context, waited bool) (func(), error) {
	releaseBackground := func() {}
	if !waited {
		select {
		case s.backgroundProbeSlots <- struct{}{}:
			releaseBackground = func() { <-s.backgroundProbeSlots }
		case <-ctx.Done():
			return nil, fmt.Errorf("wait for an agent aside for the menus: %w", ctx.Err())
		}
	}
	select {
	case s.probeSlots <- struct{}{}:
		return func() {
			<-s.probeSlots
			releaseBackground()
		}, nil
	case <-ctx.Done():
		releaseBackground()
		return nil, fmt.Errorf("wait for an agent aside for the menus: %w", ctx.Err())
	}
}

// menuKey returns what a menu of a session depends on, and false when the agent it would come from
// cannot be told, which keeps the menu out of the cache.
func (s *service) menuKey(ctx context.Context, userID, name string, sess *hubloov1.Session) (menuKey, bool) {
	exec, err := s.executors.Get(sess.GetKind())
	if err != nil {
		return menuKey{}, false
	}
	agent := ""
	if describer, ok := exec.(executor.Describer); ok {
		if agent, err = describer.Describe(ctx); err != nil {
			return menuKey{}, false
		}
	}
	return menuKey{
		menu: name, userID: userID, machineID: sess.GetMachineId(), kind: sess.GetKind(), agent: agent,
		folder: s.folder(userID, sess), settings: menuSettings(sess.GetSettings()),
	}, true
}

func (s *service) SuggestFiles(ctx context.Context, userID string, req *hubloov1.SuggestFilesRequest) (*hubloov1.SuggestFilesResponse, error) {
	sess, err := s.sessions.Get(ctx, userID, req.GetSessionId())
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	files, err := workspace.SuggestFiles(ctx, s.folder(userID, sess), req.GetQuery(), int(req.GetLimit()))
	if errors.Is(err, workspace.ErrNotAFolder) {
		// A folder that went away has no file to suggest.
		return &hubloov1.SuggestFilesResponse{}, nil
	}
	if err != nil {
		return nil, fmt.Errorf("suggest the files: %w", err)
	}
	return &hubloov1.SuggestFilesResponse{Files: files}, nil
}

// folder is the folder the agent of a session works in now: the one its git state follows, as
// when it moved into a worktree, else its worksite, else the folder of the session.
func (s *service) folder(userID string, sess *hubloov1.Session) string {
	if git, ok := s.tracker.State(userID, sess.GetId()); ok && git.GetCwd() != "" {
		return git.GetCwd()
	}
	return workingFolder(sess)
}

func (s *service) Rewind(ctx context.Context, userID string, req *hubloov1.RewindSessionRequest) (*hubloov1.RewindSessionResponse, error) {
	if req.GetClientMessageId() == "" {
		return nil, fmt.Errorf("%w: the message to go back to is missing", ErrInvalidArgument)
	}
	mode := req.GetMode()
	if mode == hubloov1.RewindMode_REWIND_MODE_UNSPECIFIED {
		mode = hubloov1.RewindMode_REWIND_MODE_CONVERSATION_AND_CODE
	}
	resp := &hubloov1.RewindSessionResponse{}
	err := s.acted(ctx, userID, req.GetSessionId(), req.GetCommandId(), func() error {
		// The conversation goes on in the agent of the session after the rewind: it is the agent
		// that runs, started when none does.
		if err := s.unarchived(ctx, userID, req.GetSessionId()); err != nil {
			return err
		}
		lr, err := s.ensureRun(ctx, userID, req.GetSessionId(), nil)
		if err != nil {
			return err
		}
		rewinder, ok := lr.run.(executor.Rewinder)
		if !ok {
			return ErrUnsupported
		}
		// The loop of the run withdraws the dropped items when the agent says the rewind is done,
		// after the tail of the turn the rewind interrupted.
		withdrawn, forget := lr.awaitRewind(req.GetClientMessageId())
		defer forget()
		// The agent stops its turn to rewind, in every mode: the cards that wait stop first, as for
		// Interrupt.
		s.cancelCards(req.GetSessionId())
		result, err := rewinder.Rewind(ctx, req.GetClientMessageId(), mode)
		resp = &hubloov1.RewindSessionResponse{
			FilesChanged: result.FilesChanged, Insertions: int32(result.Insertions), //nolint:gosec // counts of lines
			Deletions: int32(result.Deletions), SkippedLinks: int32(result.SkippedLinks), //nolint:gosec // counts of lines
		}
		switch {
		case errors.Is(err, executor.ErrRefused) && restored(result):
			// The files came back before the agent refused: the app says what came back.
			resp.Refused = true
			return nil
		case err != nil:
			return agentError(err, "rewind the session")
		case mode == hubloov1.RewindMode_REWIND_MODE_CODE:
			return nil
		}
		// The command is recorded only once the dropped items are withdrawn: an agent that stops
		// first, or a withdrawal that fails, lets the app give it again.
		select {
		case outcome := <-withdrawn:
			if outcome.err != nil {
				return fmt.Errorf("withdraw the items the rewind dropped: %w", outcome.err)
			}
			resp.Dropped = outcome.queued
			return nil
		case <-lr.done:
			select {
			case outcome := <-withdrawn:
				if outcome.err == nil {
					resp.Dropped = outcome.queued
					return nil
				}
			default:
			}
			return fmt.Errorf("%w: the agent stopped before the rewind was applied", ErrUnavailable)
		case <-ctx.Done():
			return fmt.Errorf("wait for the rewind: %w", ctx.Err())
		}
	})
	if err != nil {
		return nil, err
	}
	return resp, nil
}

// restored tells whether a rewind changed files.
func restored(result executor.RewindResult) bool {
	return len(result.FilesChanged) > 0 || result.Insertions > 0 || result.Deletions > 0
}

func (s *service) Fork(ctx context.Context, userID string, req *hubloov1.ForkSessionRequest) (*hubloov1.ForkSessionResponse, error) {
	if req.GetClientMessageId() == "" {
		return nil, fmt.Errorf("%w: the message to stop before is missing", ErrInvalidArgument)
	}
	source, err := s.sessions.Get(ctx, userID, req.GetSessionId())
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	// The fork may ask the agent of the session, which starts again first.
	if err := s.recovered(ctx, userID, req.GetSessionId()); err != nil {
		return nil, err
	}
	if req.GetCommandId() != "" {
		unlock := s.inflight.lock(userID + "\x00" + req.GetSessionId() + "\x00" + req.GetCommandId())
		defer unlock()
	}
	if earlier, ok, err := s.forked(ctx, userID, req); err != nil || ok {
		return earlier, err
	}
	// As for a duplicate, a repeat answers the fork it made, even once its folder is gone; the
	// folder is checked before an agent is asked to fork, which may start one there.
	if err := checkFolder(session.ResolveFolder(source.GetCwd())); err != nil {
		return nil, err
	}
	agentSessionID, err := s.forkAgent(ctx, userID, req)
	if err != nil {
		return nil, err
	}
	started := agentSessionID != ""
	if !started {
		// Nothing came before the message: the new session starts afresh, under a name of its own.
		exec, err := s.executors.Get(source.GetKind())
		if err != nil {
			return nil, fmt.Errorf("%w: %w", ErrInvalidArgument, err)
		}
		if agentSessionID, err = exec.NewSessionID(); err != nil {
			return nil, fmt.Errorf("name the session of the agent: %w", err)
		}
	}
	fork := &hubloov1.Session{
		MachineId: source.GetMachineId(), Kind: source.GetKind(), Cwd: session.ResolveFolder(source.GetCwd()), Title: source.GetTitle(),
		State: hubloov1.SessionState_SESSION_STATE_WAITING, Settings: proto.CloneOf(source.GetSettings()),
		ForkedFromSessionId: source.GetId(),
	}
	err = s.journal.run(ctx, userID, func(w *work) error {
		adopted, err := w.imported(agentSessionID, started)
		if err != nil {
			return err
		}
		if adopted != nil {
			// The agent wrote the conversation of the fork before this unit of work, and the import
			// of the history made a session of it meanwhile: the fork is that session.
			fork = adopted
			if err := w.inherit(source, fork); err != nil {
				return err
			}
			if err := w.adopt(req, source, fork); err != nil {
				return err
			}
			return s.linked(w, fork.GetTaskId())
		}
		if err := w.inherit(source, fork); err != nil {
			return err
		}
		if fork.Title, err = w.forkTitle(source, req.GetClientMessageId()); err != nil {
			return err
		}
		if err := w.tx.Sessions().Create(w.ctx, userID, fork); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if err := w.once(req.GetSessionId(), req.GetCommandId(), fork.GetId()); err != nil {
			return err
		}
		if err := w.claim(fork.GetId(), agentSessionID, started); err != nil {
			return err
		}
		if _, err := w.session(fork); err != nil {
			return err
		}
		if err := s.linked(w, fork.GetTaskId()); err != nil {
			return err
		}
		return w.copyBefore(req.GetSessionId(), req.GetClientMessageId(), fork.GetId())
	})
	if err != nil {
		return nil, fmt.Errorf("fork the session: %w", err)
	}
	fork = s.branchSite(ctx, userID, source, fork)
	// The fork shows the state of its folder and its pull request before its agent starts.
	s.follow(ctx, userID, fork)
	got, err := s.Get(ctx, userID, fork.GetId())
	if err != nil {
		return nil, err
	}
	return &hubloov1.ForkSessionResponse{Session: got}, nil
}

// forkAgent copies the conversation of the agent of a session before a message into a new session
// of the agent, and returns its identifier: empty when the agent has no conversation yet, or none
// before the message. The agent that runs is asked; when none does, an agent resuming the
// conversation is started aside, the session left as it is.
func (s *service) forkAgent(ctx context.Context, userID string, req *hubloov1.ForkSessionRequest) (string, error) {
	resume, started, err := s.sessions.ExecutorSessionID(ctx, userID, req.GetSessionId())
	if err != nil {
		return "", err //nolint:wrapcheck // the error of the repository
	}
	if s.run(req.GetSessionId()) == nil && !started {
		if err := s.unarchived(ctx, userID, req.GetSessionId()); err != nil {
			return "", err
		}
		return "", nil
	}
	if !started {
		resume = ""
	}
	forker, done, err := asking[executor.Forker](ctx, s, userID, req.GetSessionId(), resume)
	if err != nil {
		return "", err
	}
	defer done()
	forked, err := forker.Fork(ctx, req.GetClientMessageId())
	if err != nil {
		return "", agentError(err, "fork the session")
	}
	return forked, nil
}

// imported returns the session the import of the history made of the conversation of the agent
// sessionID, nil when there is none; another session of the service that holds it is
// ErrExists.
func (w *work) imported(sessionID string, started bool) (*hubloov1.Session, error) {
	if !started {
		return nil, nil
	}
	sess, err := w.tx.Sessions().GetByExecutorSessionID(w.ctx, w.userID, sessionID)
	if errors.Is(err, session.ErrNotFound) {
		return nil, nil
	}
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	if !sess.GetImported() {
		return nil, fmt.Errorf("executor session %s: %w", sessionID, session.ErrExists)
	}
	return sess, nil
}

// adopt makes of a session the import of the history made of the conversation of a fork the fork
// itself: out of the import and of the archive, with the settings and the title of the session
// forked. Its items are those the import read from the conversation; it gets those of the session
// forked only when the import gave it none yet.
func (w *work) adopt(req *hubloov1.ForkSessionRequest, source, fork *hubloov1.Session) error {
	if err := w.tx.Imports().Delete(w.ctx, w.userID, fork.GetId()); err != nil {
		return fmt.Errorf("take the fork back from the import: %w", err)
	}
	if err := w.once(req.GetSessionId(), req.GetCommandId(), fork.GetId()); err != nil {
		return err
	}
	fork.Archived, fork.ArchivedAutomatically = false, false
	fork.ForkedFromSessionId = source.GetId()
	fork.State = hubloov1.SessionState_SESSION_STATE_WAITING
	title, err := w.forkTitle(source, req.GetClientMessageId())
	if err != nil {
		return err
	}
	fork.Title = title
	fork.Settings = proto.CloneOf(source.GetSettings())
	if err := w.update(fork); err != nil {
		return err
	}
	items, _, err := w.tx.Items().ListPage(w.ctx, w.userID, fork.GetId(), 0, 1)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if len(items) > 0 {
		return nil
	}
	return w.copyBefore(req.GetSessionId(), req.GetClientMessageId(), fork.GetId())
}

// forked returns the session a fork command made the first time, when it was given already.
func (s *service) forked(ctx context.Context, userID string, req *hubloov1.ForkSessionRequest) (*hubloov1.ForkSessionResponse, bool, error) {
	if req.GetCommandId() == "" {
		return nil, false, nil
	}
	var earlier string
	err := s.journal.run(ctx, userID, func(w *work) error {
		fresh, result, err := w.tx.Commands().Record(w.ctx, userID, req.GetSessionId(), req.GetCommandId(), "")
		if err != nil {
			return err //nolint:wrapcheck // the error of the command log
		}
		if !fresh {
			earlier = result
		}
		return errLookedUp
	})
	if err != nil && !errors.Is(err, errLookedUp) {
		return nil, false, err
	}
	if earlier == "" {
		return nil, false, nil
	}
	got, err := s.Get(ctx, userID, earlier)
	if err != nil {
		return nil, false, err
	}
	return &hubloov1.ForkSessionResponse{Session: got}, true, nil
}

// conversation reads every item of a session, oldest first.
func (w *work) conversation(sessionID string) ([]*hubloov1.Item, error) {
	var items []*hubloov1.Item
	before := int64(0)
	for {
		page, more, err := w.tx.Items().ListPage(w.ctx, w.userID, sessionID, before, item.MaxPageLimit)
		if err != nil {
			return nil, err //nolint:wrapcheck // the error of the repository
		}
		items = append(page, items...)
		if !more || len(page) == 0 {
			return items, nil
		}
		before = page[0].GetPosition()
	}
}

// split returns the items of a session before the message of the user clientMessageID and those
// from it on; every item is before when the message is not found.
func (w *work) split(sessionID, clientMessageID string) (before, from []*hubloov1.Item, err error) {
	items, err := w.conversation(sessionID)
	if err != nil {
		return nil, nil, err
	}
	for i, it := range items {
		if it.GetUserMessage().GetClientMessageId() == clientMessageID {
			return items[:i], items[i:], nil
		}
	}
	return items, nil, nil
}

// withdraw takes an item out of the conversation and journals it: the app no longer shows it.
func (w *work) withdraw(it *hubloov1.Item) error {
	if it.GetContent() == nil {
		return nil
	}
	withdrawn := &hubloov1.Item{Id: it.GetId(), SessionId: it.GetSessionId()}
	if err := w.tx.Items().Upsert(w.ctx, w.userID, withdrawn); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	_, err := w.item(withdrawn)
	return err
}

// copyBefore copies the items of a session before the message of the user clientMessageID into
// another session, which shows the conversation it forked from, with the cards they hold and their
// assets. A card copied while it waits is lost: nothing waits for the answer of the copy.
func (w *work) copyBefore(sessionID, clientMessageID, intoID string) error {
	before, _, err := w.split(sessionID, clientMessageID)
	if err != nil {
		return err
	}
	// cards maps the items of the cards copied to their copies; lost are the cards copied while they
	// waited.
	cards := map[string]string{}
	var lost []card.Record
	for _, it := range before {
		// A message still in the queue never reached the conversation the fork copies.
		if it.GetContent() == nil || it.GetUserMessage().GetQueued() {
			continue
		}
		copied := proto.CloneOf(it)
		copied.Id, copied.SessionId, copied.Position = "", intoID, 0
		c := copied.GetCard()
		waited := c.GetState() == hubloov1.CardState_CARD_STATE_WAITING
		if waited {
			c.State = hubloov1.CardState_CARD_STATE_LOST
		}
		if err := w.tx.Items().Upsert(w.ctx, w.userID, copied); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if _, err := w.item(copied); err != nil {
			return err
		}
		if c == nil {
			continue
		}
		cards[it.GetId()] = copied.GetId()
		if waited {
			lost = append(lost, card.Record{
				SessionID: intoID, CardID: c.GetCardId(), Key: c.GetKey(), ItemID: copied.GetId(), State: c.GetState(),
			})
		}
	}
	if len(cards) == 0 {
		return nil
	}
	if err := w.tx.Cards().Copy(w.ctx, w.userID, sessionID, intoID, cards); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	for _, rec := range lost {
		if err := w.tx.Cards().Put(w.ctx, w.userID, rec); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
	}
	return nil
}
