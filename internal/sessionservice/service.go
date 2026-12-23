package sessionservice

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"golang.org/x/sync/singleflight"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/importer"
	"github.com/hubloo/hubloo/internal/inspector"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/menu"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/serverkey"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/pkg/kit/id"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// DefaultKind is the kind of a session created without one.
const DefaultKind = "claude_code"

// MaxResumes is how many times in a row the agent of a session is started again after it was lost
// while it worked: the next loss fails the session rather than crash forever. A finished turn, a
// stop, a failure or a message of the user starts the count over.
const MaxResumes = 3

type service struct {
	journal   journal
	sessions  session.SessionRepository
	items     item.ItemRepository
	users     user.UserRepository
	executors executor.Registry
	machines  machine.MachineService
	// opener opens the secrets the app seals for the service.
	opener serverkey.Opener
	// completions are those the tools of the agents gave in the turn under way.
	completions *Completions
	// waits are the cards that ask the user, while the tools that showed them wait for the answer.
	waits *card.Waits
	// watcher tells whether another process still writes the conversation of an imported session.
	watcher   history.Watcher
	inspector inspector.Inspector
	// tracker gives the last git state of each session, which the service only reads.
	tracker project.Tracker
	// sites give each session the folder its agent works in.
	sites worksite.Sites
	// tasks are told of the sessions that are their chats.
	tasks Tasks
	// taskFolders give the sessions of the tasks theirs.
	taskFolders TaskFolders
	log         zerolog.Logger

	// mu guards runs, resumes and closing; a run is added and removed under it.
	mu      sync.Mutex
	runs    map[string]*liveRun
	resumes map[string]int
	// stopped marks the sessions whose agent the user stopped since it last started: a run lost
	// meanwhile is not started again.
	stopped map[string]bool
	// exiting marks the sessions whose run ended and whose end is being applied.
	exiting map[string]bool
	closing bool
	// starting serialises the start and the stop of the agent of each session.
	starting keyedMutex
	// inflight serialises the runs of one command, so that a repeat waits for the first.
	inflight keyedMutex
	// menus keeps the menus the agents gave, so that a menu opens at once.
	menus *menuCache
	// menuProbes shares a refresh of the menus between the requests that want the menus of the
	// same agent, folder and settings meanwhile.
	menuProbes singleflight.Group
	// probeSlots holds a value for each agent running aside for the menus, at most MaxMenuProbes;
	// backgroundProbeSlots, one for each of them a refresh in the background runs, one fewer.
	probeSlots           chan struct{}
	backgroundProbeSlots chan struct{}
	// refreshes counts the refreshes of the menus under way, which Shutdown waits for.
	refreshes sync.WaitGroup
	// now is the clock, which the pruning of the commands and the menus kept read.
	now func() time.Time
	// every ticks every d until its stop function is called, for the daily pruning.
	every func(d time.Duration) (<-chan time.Time, func())
	// stopPruning ends the daily pruning.
	stopPruning context.CancelFunc
	// loops counts the goroutines reading the updates of the runs.
	loops sync.WaitGroup
	// behind counts the work left behind the answer of a request: the start of the agent of a new
	// session, the stop of the agent of a deleted one, or of one whose task was deleted.
	behind sync.WaitGroup
	// recoveries holds, by session, the recovery Resume left to the background that has not
	// ended yet; guarded by mu.
	recoveries map[string]*recovery
	// placed marks the sessions the sites were asked to place since the service started, so that a
	// provider that declined is not asked again for them; guarded by mu.
	placed map[string]bool
	// preparing holds the preparations of the worksites of new sessions under way; guarded by mu.
	preparing map[string]*preparation
	// background counts the goroutines of the work Resume leaves for after the start, which
	// stopBackground cancels.
	background     sync.WaitGroup
	followTimeout  time.Duration
	recoverTimeout time.Duration
	backgroundCtx  context.Context
	stopBackground context.CancelFunc
}

// NewSessionService returns the SessionService that keeps the sessions in s, publishes their events
// on b, runs their agents on the executors and has insp follow their inspector. The secrets the app
// seals for the service open with opener. watcher tells
// whether another process still writes the conversation of an imported session. A session whose
// settings ask for it is archived when insp sees its pull request merge, and the worksite a session
// kept is discarded when the user asks it from insp. The menus the agents give are kept in menus.
// claims is told of the conversations the sessions record, once kept. sites give each session the
// folder its agent works in: its own, or a worksite a provider prepares from it. A session stays
// waiting while one of its cards waits in waits, which the tools of the cards share. tasks are told of
// the sessions that are their chats, whose folders taskFolders gives.
func NewSessionService(
	s store.Store, b bus.Bus, sessions session.SessionRepository, items item.ItemRepository,
	users user.UserRepository, executors executor.Registry, machines machine.MachineService, opener serverkey.Opener,
	watcher history.Watcher, insp inspector.Inspector, tracker project.Tracker, completions *Completions,
	waits *card.Waits, menus menu.MenuRepository, claims importer.Claims, sites worksite.Sites, tasks Tasks,
	taskFolders TaskFolders, log zerolog.Logger,
) SessionService {
	backgroundCtx, stopBackground := context.WithCancel(context.Background())
	svc := &service{
		journal: journal{store: s, bus: b, claims: claims}, sessions: sessions, items: items, users: users, completions: completions,
		waits:     waits,
		executors: executors, machines: machines, opener: opener, watcher: watcher, inspector: insp, tracker: tracker,
		sites: sites, placed: map[string]bool{}, preparing: map[string]*preparation{}, tasks: tasks, taskFolders: taskFolders, log: log,
		runs: map[string]*liveRun{}, resumes: map[string]int{}, stopped: map[string]bool{}, exiting: map[string]bool{}, now: time.Now, every: every,
		recoveries: map[string]*recovery{}, backgroundCtx: backgroundCtx, stopBackground: stopBackground,
		followTimeout: FollowTimeout, recoverTimeout: RecoverTimeout, menus: newMenuCache(menus, log),
		probeSlots: make(chan struct{}, MaxMenuProbes), backgroundProbeSlots: make(chan struct{}, MaxMenuProbes-1),
	}
	insp.OnMerged(svc.archiveMerged)
	insp.OnDiscard(svc.discardWorksite)
	return svc
}

// archiveMerged archives a session whose pull request merged, as an archive of the service rather
// than of the user: the apps leave it open where it shows. The sessions of an execution stay, for it to
// archive them together.
func (s *service) archiveMerged(userID, sessionID string) {
	if sess, err := s.sessions.Get(context.Background(), userID, sessionID); err == nil && executes(sess) {
		return
	}
	err := s.archive(context.Background(), userID, &hubloov1.ArchiveSessionRequest{SessionId: sessionID}, true)
	if err != nil {
		s.log.Error().Err(err).Str("session_id", sessionID).Msg("archive a session whose pull request merged")
		return
	}
	s.log.Info().Str("session_id", sessionID).Msg("archived a session whose pull request merged")
}

// follow has the inspector follow a session, as kept in the repository with its credentials,
// within followTimeout: a folder whose file system or git hangs holds back no command, and its
// following goes on in the background.
func (s *service) follow(ctx context.Context, userID string, sess *hubloov1.Session) {
	ctx, cancel := context.WithTimeout(ctx, s.followTimeout)
	defer cancel()
	if err := s.inspector.Follow(ctx, userID, sess); err != nil {
		s.log.Warn().Err(err).Str("session_id", sess.GetId()).Msg("follow the inspector of a session")
	}
}

// replayedError rolls back a unit of work that found its command already applied.
type replayedError struct{ result string }

func (e replayedError) Error() string { return "COMMAND_REPLAYED" }

// once records commandID for the session in the unit of work of w, and returns replayedError when
// it was applied already. A command without an identifier always applies.
func (w *work) once(sessionID, commandID, result string) error {
	if commandID == "" {
		return nil
	}
	fresh, earlier, err := w.tx.Commands().Record(w.ctx, w.userID, sessionID, commandID, result)
	if err != nil {
		return err //nolint:wrapcheck // the error of the command log
	}
	if !fresh {
		return replayedError{result: earlier}
	}
	return nil
}

// replayed tells whether err says the command was applied already.
func replayed(err error) bool {
	var r replayedError
	return errors.As(err, &r)
}

// change applies fn to a session in a unit of work, once for commandID, and journals the session
// when fn reports a change. It returns the session as it is afterwards.
func (s *service) change(
	ctx context.Context, userID, sessionID, commandID string, fn func(sess *hubloov1.Session) bool,
) (*hubloov1.Session, error) {
	var out *hubloov1.Session
	err := s.journal.run(ctx, userID, func(w *work) error {
		sess, err := w.get(sessionID)
		if err != nil {
			return err
		}
		if err := w.once(sessionID, commandID, ""); err != nil {
			return err
		}
		out = sess
		if !fn(sess) {
			return nil
		}
		return w.update(sess)
	})
	if replayed(err) {
		return s.Get(ctx, userID, sessionID)
	}
	if err != nil {
		return nil, err
	}
	return s.present(userID, out), nil
}

// present returns a session as it leaves the service: redacted, with its last git state and the
// pull request of its branch.
func (s *service) present(userID string, sess *hubloov1.Session) *hubloov1.Session {
	out := session.Redact(sess)
	if git, ok := s.tracker.State(userID, sess.GetId()); ok {
		out.Git = proto.CloneOf(git)
		out.Git.PullRequest = s.inspector.PullRequest(sess.GetId())
	}
	return out
}

// errLookedUp rolls back the unit of work that only looked a command up.
var errLookedUp = errors.New("LOOKED_UP")

// recorded tells whether a command of the session was applied already, recording nothing.
func (s *service) recorded(ctx context.Context, userID, sessionID, commandID string) (bool, error) {
	seen := false
	err := s.journal.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		fresh, _, err := tx.Commands().Record(ctx, userID, sessionID, commandID, "")
		if err != nil {
			return err //nolint:wrapcheck // the error of the command log
		}
		seen = !fresh
		return errLookedUp
	})
	if errors.Is(err, errLookedUp) {
		return seen, nil
	}
	return false, err
}

// acted runs act once for commandID, a command that acts on the agent outside any unit of work:
// the command is recorded once act has succeeded, so that a failure lets the app try again, and a
// repeat sent while the first runs waits for its outcome. It runs after the recovery of the
// session.
func (s *service) acted(ctx context.Context, userID, sessionID, commandID string, act func() error) error {
	if _, err := s.sessions.Get(ctx, userID, sessionID); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if err := s.recovered(ctx, userID, sessionID); err != nil {
		return err
	}
	if commandID == "" {
		return act()
	}
	unlock := s.inflight.lock(userID + "\x00" + sessionID + "\x00" + commandID)
	defer unlock()
	seen, err := s.recorded(ctx, userID, sessionID, commandID)
	if err != nil || seen {
		return err
	}
	if err := act(); err != nil {
		return err
	}
	err = s.journal.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		_, _, err := tx.Commands().Record(ctx, userID, sessionID, commandID, "")
		return err //nolint:wrapcheck // logged below
	})
	if err != nil {
		// The command applied: the app is told so, and only a repeat would apply it twice.
		s.log.Error().Err(err).Str("session_id", sessionID).Msg("record a command")
	}
	return nil
}

func (s *service) Create(ctx context.Context, userID string, req *hubloov1.CreateSessionRequest) (*hubloov1.Session, error) {
	if err := validateCwd(req.GetCwd()); err != nil {
		return nil, err
	}
	cwd := session.ResolveFolder(req.GetCwd())
	settings, err := s.openSecrets(ctx, req.GetSettings())
	if err != nil {
		return nil, err
	}
	if err := validate(settings); err != nil {
		return nil, err
	}
	if err := checkText(req.GetText()); err != nil {
		return nil, err
	}
	images, err := checkImages(req.GetImages())
	if err != nil {
		return nil, err
	}
	taskID, role, err := taskLink(req)
	if err != nil {
		return nil, err
	}
	first, err := firstOf(req, role, previews(images))
	if err != nil {
		return nil, err
	}
	if role == hubloov1.TaskRole_TASK_ROLE_PANEL {
		settings = inFolder(settings)
	}
	kind := req.GetKind()
	if kind == "" {
		kind = DefaultKind
	}
	exec, err := s.executors.Get(kind)
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrInvalidArgument, err)
	}
	// The session of the agent is named before the agent starts and writes it anywhere: whoever
	// looks for it, as the import of the history, finds the session that claimed it.
	agentSessionID, err := exec.NewSessionID()
	if err != nil {
		return nil, fmt.Errorf("name the session of the agent: %w", err)
	}
	m, err := s.machines.Get(ctx)
	if err != nil {
		return nil, fmt.Errorf("read the machine: %w", err)
	}
	created := &hubloov1.Session{
		MachineId: m.GetId(), Kind: kind, Cwd: cwd,
		State:    hubloov1.SessionState_SESSION_STATE_STARTING,
		Settings: settings, TaskId: taskID, TaskRole: role, TaskStart: req.GetTaskStart(),
	}
	err = s.journal.run(ctx, userID, func(w *work) error {
		if err := w.tx.Sessions().Create(w.ctx, userID, created); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if err := w.once("", req.GetClientMessageId(), created.GetId()); err != nil {
			return err
		}
		// A repeat answers the session it made, even once its folder is gone.
		if err := checkFolder(cwd); err != nil {
			return err
		}
		if err := w.claim(created.GetId(), agentSessionID, false); err != nil {
			return err
		}
		if _, err := w.session(created); err != nil {
			return err
		}
		if err := s.linked(w, taskID); err != nil {
			return err
		}
		return s.startOn(w, first, req)
	})
	var r replayedError
	if errors.As(err, &r) {
		return s.Get(ctx, userID, r.result)
	}
	if err != nil {
		return nil, fmt.Errorf("create the session: %w", err)
	}
	// The session answers starting: its agent starts behind the answer.
	s.startBehind(userID, created.GetId(), first, images)
	return s.Get(ctx, userID, created.GetId())
}

func (s *service) Get(ctx context.Context, userID, sessionID string) (*hubloov1.Session, error) {
	got, err := s.sessions.Get(ctx, userID, sessionID)
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	return s.present(userID, got), nil
}

func (s *service) List(ctx context.Context, userID string, req *hubloov1.ListSessionsRequest) (*hubloov1.ListSessionsResponse, error) {
	page := session.Page{IncludeArchived: req.GetIncludeArchived(), Limit: int(req.GetPageSize())}
	if token := req.GetPageToken(); token != "" {
		after, afterID, err := decodePageToken(token)
		if err != nil {
			return nil, err
		}
		page.AfterUpdateTime, page.AfterID = after, afterID
	}
	resp := &hubloov1.ListSessionsResponse{}
	// The cursor is read with the sessions, in one unit of work that only reads: the stream resumes
	// after it. Each page carries the cursor of its own read; an app that pages keeps the cursor of
	// the first page, and the stream replays what changed while it read the others.
	err := s.journal.store.Read(ctx, func(ctx context.Context, tx store.Tx) error {
		cursor, err := tx.Events().Cursor(ctx, userID)
		if err != nil {
			return err //nolint:wrapcheck // the error of the event log
		}
		sessions, more, err := tx.Sessions().ListPage(ctx, userID, page)
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		resp.Cursor = cursor
		for _, sess := range sessions {
			resp.Sessions = append(resp.Sessions, s.present(userID, sess))
		}
		if more {
			last := sessions[len(sessions)-1]
			resp.NextPageToken = encodePageToken(last.GetUpdateTime().AsTime(), last.GetId())
		}
		return nil
	})
	if err != nil {
		return nil, fmt.Errorf("list the sessions: %w", err)
	}
	return resp, nil
}

// encodePageToken names the last session of a page; the token is opaque to the app.
func encodePageToken(updated time.Time, sessionID string) string {
	return base64.RawURLEncoding.EncodeToString([]byte(strconv.FormatInt(updated.UnixNano(), 10) + ":" + sessionID))
}

func decodePageToken(token string) (time.Time, string, error) {
	raw, err := base64.RawURLEncoding.DecodeString(token)
	if err != nil {
		return time.Time{}, "", fmt.Errorf("%w: malformed page token", ErrInvalidArgument)
	}
	nanos, sessionID, ok := strings.Cut(string(raw), ":")
	n, err := strconv.ParseInt(nanos, 10, 64)
	if !ok || err != nil || sessionID == "" {
		return time.Time{}, "", fmt.Errorf("%w: malformed page token", ErrInvalidArgument)
	}
	return time.Unix(0, n), sessionID, nil
}

func (s *service) Update(ctx context.Context, userID string, req *hubloov1.UpdateSessionRequest) (*hubloov1.UpdateSessionResponse, error) {
	if req.Model != nil {
		if err := validateModel(req.GetModel()); err != nil {
			return nil, err
		}
	}
	if req.Effort != nil {
		if err := validateEffort(req.GetEffort()); err != nil {
			return nil, err
		}
	}
	if req.PermissionMode != nil {
		if err := validatePermissionMode(req.GetPermissionMode()); err != nil {
			return nil, err
		}
	}
	if req.Title != nil {
		switch title := strings.TrimSpace(req.GetTitle()); {
		case title == "":
			return nil, fmt.Errorf("%w: the title is empty", ErrInvalidArgument)
		case !text.Fits(title, MaxTitleLength):
			return nil, fmt.Errorf("%w: the title has more than %d characters", ErrInvalidArgument, MaxTitleLength)
		}
	}
	if err := s.recovered(ctx, userID, req.GetSessionId()); err != nil {
		return nil, err
	}
	changed := false
	updated, err := s.change(ctx, userID, req.GetSessionId(), req.GetCommandId(), func(sess *hubloov1.Session) bool {
		changed = true
		if req.Title != nil {
			sess.Title = strings.TrimSpace(req.GetTitle())
		}
		settings := sess.GetSettings()
		if settings == nil {
			settings = &hubloov1.SessionSettings{}
			sess.Settings = settings
		}
		if req.Model != nil {
			settings.Model = req.GetModel()
		}
		if req.Effort != nil {
			settings.Effort = req.GetEffort()
		}
		if req.PermissionMode != nil {
			settings.PermissionMode = req.GetPermissionMode()
		}
		return true
	})
	if err != nil {
		return nil, err
	}
	resp := &hubloov1.UpdateSessionResponse{Session: updated}
	if !changed {
		return resp, nil
	}
	// An agent starting behind the creation of its session may have read the settings before the
	// change: it is given the change once it has started.
	unlock := s.starting.lock(req.GetSessionId())
	unlock()
	if !s.applySettings(ctx, userID, req, updated) {
		return resp, nil
	}
	// The effort, or the model left to the machine, waits for the agent at work, which the session
	// says until it starts again.
	resp.EffortPending = true
	pending, err := s.change(ctx, userID, req.GetSessionId(), "", func(sess *hubloov1.Session) bool {
		if sess.GetEffortPending() {
			return false
		}
		sess.EffortPending = true
		return true
	})
	if err != nil {
		return nil, err
	}
	resp.Session = pending
	return resp, nil
}

// applySettings gives the agent that runs the settings a request changes. The settings are kept
// already: an agent that cannot take one now takes it when it starts again. The effort, and a
// model left to the settings of the machine, apply only at a start: an idle agent is started again
// with them, a busy one, at work or waiting for an answer, takes them once it is idle, which
// applySettings reports.
func (s *service) applySettings(
	ctx context.Context, userID string, req *hubloov1.UpdateSessionRequest, sess *hubloov1.Session,
) bool {
	lr := s.run(req.GetSessionId())
	if lr == nil {
		return false
	}
	log := s.log.With().Str("session_id", req.GetSessionId()).Logger()
	atStart := false
	if req.Model != nil {
		err := lr.run.SetModel(ctx, req.GetModel())
		switch {
		case err == nil:
			s.relearnEffort(ctx, lr, sess)
		case errors.Is(err, executor.ErrUnsupported):
			atStart = true
		default:
			log.Warn().Err(err).Msg("change the model of the agent")
		}
	}
	if req.PermissionMode != nil {
		if err := lr.run.SetPermissionMode(ctx, req.GetPermissionMode()); err != nil {
			log.Warn().Err(err).Msg("change the permission mode of the agent")
		}
	}
	if req.Effort != nil {
		err := lr.run.SetEffort(ctx, req.GetEffort())
		switch {
		case err == nil:
		case errors.Is(err, executor.ErrUnsupported):
			atStart = true
		default:
			log.Warn().Err(err).Msg("change the effort of the agent")
		}
	}
	if !atStart {
		return false
	}
	if busy(sess) || s.cardsWait(req.GetSessionId()) {
		return true
	}
	if err := s.restart(ctx, userID, req.GetSessionId(), nil); err != nil {
		log.Warn().Err(err).Msg("start the agent again with its new settings")
		return true
	}
	return false
}

// relearnEffort asks the agent of a session that names no effort which one it runs with once it
// switched model, which applies the effort of the model it switched to: the menu of the models
// tells it at once, rather than the effort of the model it left.
func (s *service) relearnEffort(ctx context.Context, lr *liveRun, sess *hubloov1.Session) {
	lr.effort.Store(nil)
	lister, ok := lr.run.(executor.ModelLister)
	if !ok || sess.GetSettings().GetEffort() != "" {
		return
	}
	askCtx, cancel := context.WithTimeout(ctx, relearnTimeout)
	defer cancel()
	models, err := lister.Models(askCtx)
	if err != nil {
		lr.log.Debug().Err(err).Msg("ask the agent the effort it runs with")
		return
	}
	lr.keepRunning(models)
}

// relearnTimeout bounds how long a change of model waits for the agent to tell its effort.
const relearnTimeout = 5 * time.Second

// restart stops the idle agent of a session and starts it again where it stood, to take what
// applies only at a start. It holds the lock of the session throughout, so that no message slips
// between the stop and the start, and starts nothing when the agent is no longer idle, as the
// session reads under the lock: busy, or with messages in its queue, which the agent takes first;
// the next idle state of the agent tries again. A restart for a pending effort also gives up when
// the effort no longer waits, or when its run was given a message since it decided.
func (s *service) restart(ctx context.Context, userID, sessionID string, guard *restartGuard) error {
	unlock := s.starting.lock(sessionID)
	defer unlock()
	if guard != nil && (s.run(sessionID) != guard.run || guard.run.sends.Load() != guard.sends || !guard.run.settled()) {
		return nil
	}
	sess, err := s.sessions.Get(ctx, userID, sessionID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if guard != nil && !sess.GetEffortPending() {
		return nil
	}
	if idle, err := s.idle(ctx, userID, sess); err != nil || !idle {
		return err
	}
	if err := s.stopRunLocked(ctx, sessionID); err != nil {
		return err
	}
	_, err = s.ensureRunLocked(ctx, userID, sessionID, nil)
	return err
}

// idle tells whether the agent of a session, as it reads now, is in no turn and has no message left in its
// queue: stopping it loses nothing.
func (s *service) idle(ctx context.Context, userID string, sess *hubloov1.Session) (bool, error) {
	if busy(sess) || s.cardsWait(sess.GetId()) {
		return false, nil
	}
	queued, err := s.queued(ctx, userID, sess.GetId())
	return err == nil && !queued, err
}

// queued tells whether messages of the user wait in the queue of the agent of a session.
func (s *service) queued(ctx context.Context, userID, sessionID string) (bool, error) {
	queued := false
	err := ownItems(ctx, s.items, userID, sessionID, func(it *hubloov1.Item) (bool, error) {
		queued = it.GetUserMessage().GetQueued()
		return !queued, nil
	})
	return queued, err
}

func (s *service) Send(ctx context.Context, userID string, req *hubloov1.SendMessageRequest) error {
	if strings.TrimSpace(req.GetText()) == "" && len(req.GetImages()) == 0 {
		return fmt.Errorf("%w: the message is empty", ErrInvalidArgument)
	}
	if err := checkText(req.GetText()); err != nil {
		return err
	}
	images, err := checkImages(req.GetImages())
	if err != nil {
		return err
	}
	if err := s.waitPrepared(ctx, req.GetSessionId()); err != nil {
		return err
	}
	// The settings are refused before anything is done, as when a session is created: a relaunch
	// would store them.
	settings := req.GetSettings()
	if settings != nil {
		if settings, err = s.openSecrets(ctx, settings); err != nil {
			return err
		}
		if err := validate(settings); err != nil {
			return err
		}
	}
	return s.acted(ctx, userID, req.GetSessionId(), req.GetClientMessageId(), func() error {
		m := &hubloov1.UserMessage{
			ClientMessageId: req.GetClientMessageId(), Text: req.GetText(), Images: previews(images),
		}
		// A message answers only the cards the user saw waiting as they sent it, and images answer
		// none: any other message goes to the agent, queued behind its cards unless it is sent now.
		if len(images) == 0 && len(req.GetAnswersCardIds()) > 0 {
			answered, err := s.answerCards(ctx, userID, req.GetSessionId(), req.GetAnswersCardIds(), m)
			if err != nil {
				return err
			}
			if answered {
				s.answered(ctx, userID, req.GetSessionId())
				return nil
			}
		}
		return s.deliver(ctx, userID, req.GetSessionId(), m, images, settings, req.GetNow())
	})
}

// deliver gives the agent of a session the message m of the user and its images, starting the
// agent when it is not running, as Send does; settings are those of the request, for a session
// taken back from the import. A message sent now cancels the cards that wait, as its turn stops.
func (s *service) deliver(
	ctx context.Context, userID, sessionID string, m *hubloov1.UserMessage, images []executor.Image,
	settings *hubloov1.SessionSettings, now bool,
) error {
	gone, err := s.folderGone(ctx, userID, sessionID)
	if err != nil {
		return err
	}
	if err := s.relaunch(ctx, userID, sessionID, settings); err != nil {
		return err
	}
	s.forgetResumes(sessionID)
	// The lock of the session holds from the start of the agent to the message, so that no restart
	// stops the agent before it has the message.
	unlock := s.starting.lock(sessionID)
	defer unlock()
	if !gone {
		if err := s.renewFolders(ctx, userID, sessionID); err != nil {
			return err
		}
	}
	// An agent that cannot start fails the session, the message kept in its conversation.
	lr, err := s.ensureRunLocked(ctx, userID, sessionID, m)
	if errors.Is(err, errMessageKept) {
		// The conversation holds the message and says why its agent did not start: the app has
		// nothing to send again, and a repeat finds the message recorded.
		return nil
	}
	if err != nil {
		return err
	}
	if gone {
		s.noticeFolderMissing(lr, m.GetClientMessageId())
	}
	if ref := m.GetCardAction(); ref != nil {
		lr.act(m.GetClientMessageId(), ref)
	}
	if m.GetSender() != nil {
		lr.sign(m)
	} else {
		// Before the agent has the message, so that a task it blocks again in answer stays blocked.
		s.answered(ctx, userID, sessionID)
	}
	if now {
		// The turn under way stops for the message, the cards that wait first, as for Interrupt.
		s.cancelCards(sessionID)
	}
	if err := lr.give(ctx, m.GetClientMessageId(), m.GetText(), images, now); err != nil {
		s.forgetFolderNotice(lr)
		return fmt.Errorf("%w: %w", ErrUnavailable, err)
	}
	return nil
}

// answerCards answers the cards cardIDs of a session that still wait with the message m of the
// user, in the user's own words, and tells whether one was: the message is then kept in the
// conversation and given to no agent, whose tools return it. Only the cards the user saw are
// named, so a message sent before a card reached the app never answers it. The cards are answered
// before the message is kept, so that a message whose cards all ended meanwhile goes to the agent;
// the agent writes nothing after it before the model has answered its tool. A call that ends just
// as its card is answered, as the agent is interrupted, keeps the answer on the card all the
// same, but returns it to no agent.
func (s *service) answerCards(
	ctx context.Context, userID, sessionID string, cardIDs []string, m *hubloov1.UserMessage,
) (bool, error) {
	answered := 0
	for _, cardID := range cardIDs {
		// A typed answer passes every check: only a card that does not wait, as one that ended or
		// another session's, refuses it.
		if s.waits.Resolve(sessionID, cardID, card.Outcome{
			State:  hubloov1.CardState_CARD_STATE_ANSWERED,
			Answer: &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Text{Text: m.GetText()}},
		}) == nil {
			answered++
		}
	}
	if answered == 0 {
		return false, nil
	}
	s.log.Debug().Str("session_id", sessionID).Int("cards", answered).Msg("cards answered in the words of the user")
	return true, s.journal.run(ctx, userID, func(w *work) error { return w.message(sessionID, m) })
}

// folderGone tells whether the folder of a session is gone while its agent still runs there. With
// no agent running, it refuses the message with ErrFolderMissing as a duplicate or a fork does,
// changing nothing: a new agent would start in a folder that is not there.
func (s *service) folderGone(ctx context.Context, userID, sessionID string) (bool, error) {
	sess, err := s.sessions.Get(ctx, userID, sessionID)
	if err != nil {
		return false, err //nolint:wrapcheck // the error of the repository
	}
	if sess.GetCwd() == "" || sess.GetWorksite() != nil {
		// A worksite is prepared again where it went, whatever became of the folder of the user.
		return false, nil
	}
	// A folder that takes too long to check, as on a sleeping mount, is not judged gone.
	checked, err := checkFolderWithin(ctx, sess.GetCwd(), session.FolderTimeout)
	if !checked || err == nil {
		return false, nil
	}
	if s.run(sessionID) == nil {
		// What the folder failed on is left out: the app shows the code.
		return false, ErrFolderMissing
	}
	return true, nil
}

// noticeFolderMissing has the conversation of a session say that its folder is gone while its
// agent still works there, once for the run: the loop of the run writes the notice after the
// message of the user clientMessageID, about to be given, once it keeps it; after the next message
// it keeps when the message has no identifier.
func (s *service) noticeFolderMissing(lr *liveRun, clientMessageID string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !lr.folderNoticed {
		lr.folderNoticed, lr.folderNotice, lr.folderNoticeFor = true, true, clientMessageID
	}
}

// forgetFolderNotice takes back the notice noticeFolderMissing asked for, when the message it was
// to follow never reached the agent.
func (s *service) forgetFolderNotice(lr *liveRun) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if lr.folderNotice {
		lr.folderNoticed, lr.folderNotice, lr.folderNoticeFor = false, false, ""
	}
}

// writeFolderNotice writes the notice noticeFolderMissing asked for, if it waits for the message
// of the user clientMessageID the loop just kept.
func (s *service) writeFolderNotice(ctx context.Context, lr *liveRun, clientMessageID string) {
	s.mu.Lock()
	due := lr.folderNotice && (lr.folderNoticeFor == "" || lr.folderNoticeFor == clientMessageID)
	if due {
		lr.folderNotice, lr.folderNoticeFor = false, ""
	}
	s.mu.Unlock()
	if !due {
		return
	}
	if err := s.journal.run(ctx, lr.userID, func(w *work) error {
		return w.notice(lr.sessionID, &hubloov1.Notice{Kind: hubloov1.NoticeKind_NOTICE_KIND_FOLDER_MISSING})
	}); err != nil {
		lr.log.Error().Err(err).Msg("say that the folder of the session is gone")
	}
}

// relaunch takes back the session a message is written in: out of the archive, and out of the
// import of the history, which owns an imported session until the service runs it, with settings
// when it has none. An imported session whose conversation another process still writes is
// refused, changing nothing. All of it lands in one unit of work, so that no import writes into the
// session once its agent may run.
func (s *service) relaunch(ctx context.Context, userID, sessionID string, settings *hubloov1.SessionSettings) error {
	return s.journal.run(ctx, userID, func(w *work) error {
		sess, err := w.get(sessionID)
		if err != nil {
			return err
		}
		changed := false
		if sess.GetImported() {
			if changed, err = s.release(w, sess, settings); err != nil {
				return err
			}
		}
		if sess.GetArchived() {
			sess.Archived, sess.ArchivedAutomatically, changed = false, false, true
		}
		if !changed {
			return nil
		}
		return w.update(sess)
	})
}

// release takes an imported session back from the import, unless another process still writes
// its conversation, and gives it settings when it has none. It tells whether the session changed:
// a session taken back always does, so that it changes now, the time of its relaunch, rather
// than when its conversation was last written.
func (s *service) release(w *work, sess *hubloov1.Session, settings *hubloov1.SessionSettings) (bool, error) {
	state, err := w.tx.Imports().Get(w.ctx, w.userID, sess.GetId())
	if errors.Is(err, history.ErrImportNotFound) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("find the import of the session: %w", err)
	}
	if live, err := s.watcher.IsLive(w.ctx, history.Conversation{Path: state.Path}); err == nil && live {
		return false, ErrSessionLive
	}
	if err := w.tx.Imports().Delete(w.ctx, w.userID, sess.GetId()); err != nil {
		return false, fmt.Errorf("take the session back from the import: %w", err)
	}
	if settings != nil && proto.Size(sess.GetSettings()) == 0 {
		sess.Settings = proto.CloneOf(settings)
	}
	return true, nil
}

func (s *service) Withdraw(ctx context.Context, userID string, req *hubloov1.WithdrawMessageRequest) (bool, error) {
	withdrawn := false
	err := s.acted(ctx, userID, req.GetSessionId(), "", func() error {
		lr, err := s.withdrawWithoutRun(ctx, userID, req, &withdrawn)
		if err != nil || lr == nil {
			return err
		}
		// A message that opened a turn of its own, or that the agent took, waits in no queue.
		withdrawer, ok := lr.run.(executor.Withdrawer)
		if !ok || !lr.waits(req.GetClientMessageId()) {
			return nil
		}
		withdrawn, err = withdrawer.Withdraw(ctx, req.GetClientMessageId())
		if err != nil && !errors.Is(err, executor.ErrStopped) {
			return fmt.Errorf("%w: %w", ErrUnavailable, err)
		}
		return nil
	})
	return withdrawn, err
}

// withdrawWithoutRun withdraws a message waiting in the queue of no agent, as before the recovery
// of its session, and returns nil; or returns the agent that runs, whose queue holds the message.
// No agent starts meanwhile, which would take the messages of the queue.
func (s *service) withdrawWithoutRun(
	ctx context.Context, userID string, req *hubloov1.WithdrawMessageRequest, withdrawn *bool,
) (*liveRun, error) {
	unlock := s.starting.lock(req.GetSessionId())
	defer unlock()
	if lr := s.run(req.GetSessionId()); lr != nil {
		return lr, nil
	}
	ids, err := s.untakenItems(ctx, userID, req.GetSessionId())
	if err != nil {
		return nil, err
	}
	return nil, s.journal.run(ctx, userID, func(w *work) error {
		var err error
		*withdrawn, err = w.withdrawQueued(ids, req.GetClientMessageId())
		return err
	})
}

func (s *service) SendNow(ctx context.Context, userID string, req *hubloov1.SendMessageNowRequest) (bool, error) {
	sent := false
	err := s.acted(ctx, userID, req.GetSessionId(), "", func() error {
		lr := s.run(req.GetSessionId())
		// A message that opened a turn of its own, or that the agent took, waits in no queue.
		if lr == nil || !lr.waits(req.GetClientMessageId()) {
			return nil
		}
		// The turn under way stops for the message, the cards that wait first, as for Interrupt.
		s.cancelCards(req.GetSessionId())
		var err error
		if nower, ok := lr.run.(executor.NowSender); ok {
			err = nower.SendNow(ctx, req.GetClientMessageId())
		} else {
			// An agent that cannot make way for the message stops its turn: the queue comes next.
			err = lr.run.Interrupt(ctx, []string{req.GetClientMessageId()})
		}
		if err != nil && !errors.Is(err, executor.ErrStopped) {
			return fmt.Errorf("%w: %w", ErrUnavailable, err)
		}
		sent = err == nil
		return nil
	})
	return sent, err
}

func (s *service) Interrupt(ctx context.Context, userID string, req *hubloov1.InterruptSessionRequest) error {
	return s.acted(ctx, userID, req.GetSessionId(), req.GetCommandId(), func() error {
		// The agent is not known to abandon a call that waits for the user as it stops: the cards
		// stop waiting first.
		s.cancelCards(req.GetSessionId())
		lr := s.run(req.GetSessionId())
		if lr == nil {
			return nil
		}
		err := lr.run.Interrupt(ctx, req.GetQueuedClientMessageIds())
		if err != nil && !errors.Is(err, executor.ErrStopped) {
			return fmt.Errorf("%w: %w", ErrUnavailable, err)
		}
		return nil
	})
}

func (s *service) Answer(ctx context.Context, userID string, req *hubloov1.AnswerPermissionRequest) error {
	if req.GetFeedback() != "" && req.GetAllow() {
		return fmt.Errorf("%w: feedback refuses the tool", ErrInvalidArgument)
	}
	if len(req.GetAnswers()) > 0 && !req.GetAllow() {
		return fmt.Errorf("%w: answers go with allow", ErrInvalidArgument)
	}
	return s.acted(ctx, userID, req.GetSessionId(), req.GetCommandId(), func() error {
		lr := s.run(req.GetSessionId())
		if lr == nil {
			return fmt.Errorf("%w: the agent is not running", ErrPermissionNotFound)
		}
		err := lr.run.Answer(ctx, executor.Answer{
			RequestID: req.GetRequestId(), Allow: req.GetAllow(), Always: req.GetAlways(), Message: req.GetMessage(),
			Answers: req.GetAnswers(), Feedback: req.GetFeedback(),
		})
		switch {
		case errors.Is(err, executor.ErrUnknownPermission), errors.Is(err, executor.ErrStopped):
			return fmt.Errorf("%w: %w", ErrPermissionNotFound, err)
		case errors.Is(err, executor.ErrInvalidAnswer):
			return fmt.Errorf("%w: %w", ErrInvalidArgument, err)
		case err != nil:
			return fmt.Errorf("%w: %w", ErrUnavailable, err)
		}
		return nil
	})
}

func (s *service) AnswerCard(ctx context.Context, userID string, req *hubloov1.AnswerCardRequest) error {
	// The comment reaches the agent as a message does, bound as one.
	if len(req.GetAnswer().GetComment()) > MaxText {
		return fmt.Errorf("%w: the comment of an answer weighs at most %d bytes", ErrInvalidArgument, MaxText)
	}
	o := card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: req.GetAnswer()}
	_, typed := req.GetAnswer().GetAnswer().(*hubloov1.CardAnswer_Text)
	switch {
	case req.GetDecline():
		o = card.Outcome{State: hubloov1.CardState_CARD_STATE_DECLINED, Comment: req.GetAnswer().GetComment()}
	case req.GetAnswer().GetAnswer() == nil:
		return fmt.Errorf("%w: the answer is missing", card.ErrInvalidAnswer)
	case typed:
		// Only a message of the composer answers in words (Send), which passes every check.
		return fmt.Errorf("%w: a card is answered in words by a message", card.ErrInvalidAnswer)
	}
	return s.acted(ctx, userID, req.GetSessionId(), req.GetCommandId(), func() error {
		if err := s.waits.Resolve(req.GetSessionId(), req.GetCardId(), o); err != nil {
			return err //nolint:wrapcheck // CARD_NOT_WAITING or INVALID_ANSWER, which the app is told
		}
		s.log.Debug().Str("session_id", req.GetSessionId()).Str("card_id", req.GetCardId()).Str("state", o.State.String()).
			Msg("card answered")
		return nil
	})
}

func (s *service) ActOnCard(ctx context.Context, userID string, req *hubloov1.ActOnCardRequest) error {
	if err := s.waitPrepared(ctx, req.GetSessionId()); err != nil {
		return err
	}
	return s.acted(ctx, userID, req.GetSessionId(), req.GetCommandId(), func() error {
		sentence, err := s.clicked(ctx, userID, req)
		if err != nil {
			return err
		}
		// The message takes the identifier of the command, by which the app knows the item of its
		// click.
		clientMessageID := req.GetCommandId()
		if clientMessageID == "" {
			if clientMessageID, err = id.New("msg"); err != nil {
				return err //nolint:wrapcheck // the error of the kit
			}
		}
		m := &hubloov1.UserMessage{
			ClientMessageId: clientMessageID, Text: sentence,
			CardAction: &hubloov1.CardActionRef{CardId: req.GetCardId(), ActionId: req.GetActionId()},
		}
		// The cards that wait keep waiting: a button of a card is no answer to another.
		if err := s.deliver(ctx, userID, req.GetSessionId(), m, nil, nil, false); err != nil {
			return err
		}
		s.log.Debug().Str("session_id", req.GetSessionId()).Str("card_id", req.GetCardId()).Str("action_id", req.GetActionId()).
			Msg("card acted on")
		return nil
	})
}

// clicked returns the message the agent is given for the button of a card the user clicked: a
// sentence in English, whatever the language of the app, naming the button and the card as the
// user saw them. A card withdrawn, as by a rewind, holds no button any more.
func (s *service) clicked(ctx context.Context, userID string, req *hubloov1.ActOnCardRequest) (string, error) {
	var c *hubloov1.Card
	err := s.journal.store.Read(ctx, func(ctx context.Context, tx store.Tx) error {
		rec, err := tx.Cards().Get(ctx, userID, req.GetSessionId(), req.GetCardId())
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		it, err := tx.Items().Get(ctx, userID, rec.ItemID)
		if err != nil && !errors.Is(err, item.ErrNotFound) {
			return err //nolint:wrapcheck // the error of the repository
		}
		c = it.GetCard()
		return nil
	})
	if err != nil {
		return "", err //nolint:wrapcheck // the error of the unit of work
	}
	for _, a := range c.GetActions() {
		if a.GetActionId() == req.GetActionId() {
			return fmt.Sprintf("The user clicked “%s” on the card “%s”.", a.GetLabel(), c.GetTitle()), nil
		}
	}
	return "", fmt.Errorf("%w: the card shows no button %s", card.ErrCardNotFound, req.GetActionId())
}

// cancelCards cancels every card of a session that waits: their tools return at once, whether or
// not the agent abandons their calls.
func (s *service) cancelCards(sessionID string) {
	for _, cardID := range s.waits.Waiting(sessionID) {
		// A card that ended since it was listed is left as it ended.
		_ = s.waits.Resolve(sessionID, cardID, card.Outcome{State: hubloov1.CardState_CARD_STATE_CANCELLED})
	}
}

func (s *service) Stop(ctx context.Context, userID string, req *hubloov1.StopSessionRequest) error {
	s.cutPreparation(req.GetSessionId())
	return s.acted(ctx, userID, req.GetSessionId(), req.GetCommandId(), func() error {
		if err := s.stopRun(ctx, req.GetSessionId()); err != nil {
			return err
		}
		// Without an agent, nothing works any more: the session waits for the user.
		_, err := s.change(ctx, userID, req.GetSessionId(), "", settle)
		return err
	})
}

// busy tells whether the agent of a session is in a turn: at work, or waiting for the answer to a
// question it asked in the middle of it. A busy agent is never started again by the service.
func busy(sess *hubloov1.Session) bool {
	return active(sess.GetState()) || len(sess.GetPendingPermissions()) > 0
}

// cardsWait tells whether a card that asks waits for the user in a session: its agent is in the
// middle of its turn, as while a question waits.
func (s *service) cardsWait(sessionID string) bool {
	return len(s.waits.Waiting(sessionID)) > 0
}

// settle leaves a session whose agent ended waiting for the user, unless it is done or failed,
// and drops the questions it waited an answer for. It reports whether it changed the session.
func settle(sess *hubloov1.Session) bool {
	changed := len(sess.GetPendingPermissions()) > 0
	sess.PendingPermissions = nil
	if active(sess.GetState()) || sess.GetState() == hubloov1.SessionState_SESSION_STATE_UNSPECIFIED {
		sess.State = hubloov1.SessionState_SESSION_STATE_WAITING
		changed = true
	}
	return changed
}

func (s *service) Complete(ctx context.Context, userID string, req *hubloov1.CompleteSessionRequest) (*hubloov1.Session, error) {
	if err := s.recovered(ctx, userID, req.GetSessionId()); err != nil {
		return nil, err
	}
	return s.change(ctx, userID, req.GetSessionId(), req.GetCommandId(), func(sess *hubloov1.Session) bool {
		if sess.GetState() == hubloov1.SessionState_SESSION_STATE_DONE {
			return false
		}
		sess.State = hubloov1.SessionState_SESSION_STATE_DONE
		return true
	})
}

func (s *service) MarkRead(ctx context.Context, userID string, req *hubloov1.MarkReadRequest) error {
	err := s.journal.run(ctx, userID, func(w *work) error {
		sess, err := w.get(req.GetSessionId())
		if err != nil {
			return err
		}
		if err := w.once(req.GetSessionId(), req.GetCommandId(), ""); err != nil {
			return err
		}
		cursor, err := w.tx.Events().Cursor(w.ctx, userID)
		if err != nil {
			return err //nolint:wrapcheck // the error of the event log
		}
		if err := w.tx.ReadCursors().Read(w.ctx, userID, req.GetSessionId(), cursor); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if !sess.GetUnread() {
			return nil
		}
		sess.Unread = false
		_, err = w.session(sess)
		return err
	})
	if replayed(err) {
		return nil
	}
	return err
}

func (s *service) Archive(ctx context.Context, userID string, req *hubloov1.ArchiveSessionRequest) error {
	return s.archive(ctx, userID, req, false)
}

// archive archives the session of req; automatically tells an archive the service makes on its
// own from one of the user. A session already archived keeps the archive it has.
func (s *service) archive(ctx context.Context, userID string, req *hubloov1.ArchiveSessionRequest, automatically bool) error {
	s.cutPreparation(req.GetSessionId())
	return s.acted(ctx, userID, req.GetSessionId(), req.GetCommandId(), func() error {
		// An archived session runs no agent; its next message starts one again.
		if err := s.stopRun(ctx, req.GetSessionId()); err != nil {
			return err
		}
		_, err := s.change(ctx, userID, req.GetSessionId(), "", func(sess *hubloov1.Session) bool {
			changed := settle(sess)
			if !sess.GetArchived() {
				sess.Archived, sess.ArchivedAutomatically, changed = true, automatically, true
			}
			return changed
		})
		if err != nil {
			return err
		}
		s.inspector.Unfollow(req.GetSessionId())
		s.forgetPlacing(req.GetSessionId())
		s.releaseBehind(userID, req.GetSessionId())
		return nil
	})
}

func (s *service) Unarchive(ctx context.Context, userID string, req *hubloov1.UnarchiveSessionRequest) error {
	if err := s.recovered(ctx, userID, req.GetSessionId()); err != nil {
		return err
	}
	_, err := s.change(ctx, userID, req.GetSessionId(), req.GetCommandId(), func(sess *hubloov1.Session) bool {
		if !sess.GetArchived() {
			return false
		}
		sess.Archived, sess.ArchivedAutomatically = false, false
		return true
	})
	if err != nil {
		return err
	}
	sess, err := s.sessions.Get(ctx, userID, req.GetSessionId())
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	s.follow(ctx, userID, sess)
	return nil
}

func (s *service) Duplicate(ctx context.Context, userID string, req *hubloov1.DuplicateSessionRequest) (*hubloov1.Session, error) {
	source, err := s.sessions.Get(ctx, userID, req.GetSessionId())
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	exec, err := s.executors.Get(source.GetKind())
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrInvalidArgument, err)
	}
	// As for a new session, the session of the agent is named before anything writes it.
	agentSessionID, err := exec.NewSessionID()
	if err != nil {
		return nil, fmt.Errorf("name the session of the agent: %w", err)
	}
	duplicate := &hubloov1.Session{
		MachineId: source.GetMachineId(), Kind: source.GetKind(), Cwd: session.ResolveFolder(source.GetCwd()), Title: source.GetTitle(),
		State: hubloov1.SessionState_SESSION_STATE_WAITING, Settings: proto.CloneOf(source.GetSettings()),
	}
	err = s.journal.run(ctx, userID, func(w *work) error {
		if err := w.inherit(source, duplicate); err != nil {
			return err
		}
		// Its conversation is empty and nothing starts its agent: its user writes first.
		duplicate.TaskStart = hubloov1.TaskStart_TASK_START_UNSPECIFIED
		if err := w.tx.Sessions().Create(w.ctx, userID, duplicate); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if err := w.once(req.GetSessionId(), req.GetCommandId(), duplicate.GetId()); err != nil {
			return err
		}
		// As for a new session, a repeat answers the duplicate it made, even once its folder is gone.
		if err := checkFolder(duplicate.GetCwd()); err != nil {
			return err
		}
		if err := w.claim(duplicate.GetId(), agentSessionID, false); err != nil {
			return err
		}
		if _, err := w.session(duplicate); err != nil {
			return err
		}
		return s.linked(w, duplicate.GetTaskId())
	})
	var r replayedError
	if errors.As(err, &r) {
		return s.Get(ctx, userID, r.result)
	}
	if err != nil {
		return nil, fmt.Errorf("duplicate the session: %w", err)
	}
	duplicate = s.branchSite(ctx, userID, source, duplicate)
	// The duplicate shows the state of its folder and its pull request before its agent starts.
	s.follow(ctx, userID, duplicate)
	return s.Get(ctx, userID, duplicate.GetId())
}

func (s *service) Delete(ctx context.Context, userID string, req *hubloov1.DeleteSessionRequest) error {
	sessionID, commandID := req.GetSessionId(), req.GetCommandId()
	if commandID != "" {
		// The command is looked up before the session, which a first delete took away.
		unlock := s.inflight.lock(userID + "\x00" + sessionID + "\x00" + commandID)
		defer unlock()
		if seen, err := s.recorded(ctx, userID, sessionID, commandID); err != nil || seen {
			return err
		}
	}
	sess, err := s.sessions.Get(ctx, userID, sessionID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	s.cutPreparation(sessionID)
	if sess.GetParentSessionId() != "" {
		return fmt.Errorf("%w: a sub-agent goes with the session it belongs to", ErrInvalidArgument)
	}
	if err := s.recovered(ctx, userID, sessionID); err != nil {
		return err
	}
	// The session leaves at once and its agent stops behind the answer, what it still says dropped.
	// The lock of the session holds until the session is gone, so that no agent starts for it.
	unlock := s.starting.lock(sessionID)
	lr := s.drop(sessionID)
	s.inspector.Unfollow(sessionID)
	var deleted []string
	err = s.journal.run(ctx, userID, func(w *work) error {
		if err := w.once(sessionID, commandID, ""); err != nil {
			return err
		}
		current, err := w.get(sessionID)
		if err != nil {
			return err
		}
		if deleted, err = w.delete(sessionID); err != nil {
			return err
		}
		return s.linked(w, current.GetTaskId())
	})
	if err != nil && !replayed(err) && lr != nil {
		// The session stays, its agent stopped as the user stops one.
		s.undrop(context.WithoutCancel(ctx), lr)
	}
	unlock()
	released := worksite.Site{}
	if err == nil && !s.shared(ctx, userID, sess) {
		released = siteOf(sess)
	}
	s.stopBehind(lr, sessionID, released)
	// The tools of the cards end with the agent, which stops behind the answer: they stop waiting
	// now, and find the session gone.
	s.cancelCards(sessionID)
	if replayed(err) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("delete the session: %w", err)
	}
	s.mu.Lock()
	for _, id := range deleted {
		delete(s.stopped, id)
		delete(s.resumes, id)
		delete(s.placed, id)
	}
	s.mu.Unlock()
	return nil
}

func (s *service) ListItems(ctx context.Context, userID string, req *hubloov1.ListItemsRequest) (*hubloov1.ListItemsResponse, error) {
	sessionID, before, limit := req.GetSessionId(), req.GetBefore(), int(req.GetLimit())
	var (
		items []*hubloov1.Item
		more  bool
		err   error
	)
	switch req.GetAgentScope() {
	case hubloov1.AgentScope_AGENT_SCOPE_MAIN:
		items, more, err = s.items.ListAgentPage(ctx, userID, sessionID, "", before, limit)
	case hubloov1.AgentScope_AGENT_SCOPE_AGENT:
		if req.GetAgentId() == "" {
			return nil, fmt.Errorf("%w: the sub-agent of the page is missing", ErrInvalidArgument)
		}
		items, more, err = s.items.ListAgentPage(ctx, userID, sessionID, req.GetAgentId(), before, limit)
	case hubloov1.AgentScope_AGENT_SCOPE_UNSPECIFIED:
		items, more, err = s.items.ListPage(ctx, userID, sessionID, before, limit)
	default:
		// A scope this service does not know reads every agent: an app that asked for one agent
		// keeps that agent's items of the page.
		items, more, err = s.items.ListPage(ctx, userID, sessionID, before, limit)
	}
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	return &hubloov1.ListItemsResponse{Items: s.withStreamed(userID, sessionID, items), HasMore: more}, nil
}

// keyedMutex is a mutex per key, kept while someone holds or waits for it.
type keyedMutex struct {
	mu    sync.Mutex
	locks map[string]*keyedLock
}

type keyedLock struct {
	mu      sync.Mutex
	holders int
}

// lock locks key and returns the function that unlocks it.
func (k *keyedMutex) lock(key string) func() {
	k.mu.Lock()
	if k.locks == nil {
		k.locks = map[string]*keyedLock{}
	}
	l := k.locks[key]
	if l == nil {
		l = &keyedLock{}
		k.locks[key] = l
	}
	l.holders++
	k.mu.Unlock()
	l.mu.Lock()
	return func() {
		l.mu.Unlock()
		k.mu.Lock()
		l.holders--
		if l.holders == 0 {
			delete(k.locks, key)
		}
		k.mu.Unlock()
	}
}
