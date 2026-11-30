package project

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/workspace"
)

// ErrTrackerClosed is returned when a closed Tracker is asked to track a session.
var ErrTrackerClosed = errors.New("TRACKER_CLOSED")

const (
	// DefaultRefresh is the longest the git state of a session goes without being read again,
	// for what no notification reaches: a fetch that moves the default branch under the commits
	// of the branch.
	DefaultRefresh = 30 * time.Second
	// shownCommits is how many commits of its branch a state holds, the newest: the inspector
	// shows three and counts the others.
	shownCommits = 20
	// countedCommits bounds the commits of a branch counted: past it, the count is marked
	// truncated.
	countedCommits = 500
)

// Update is a new git state of a tracked session, to journal as durable events.
type Update struct {
	UserID    string
	SessionID string
	// Git is the new git state.
	Git *hubloov1.GitState
	// Project is the project of the session when it was just created, nil otherwise.
	Project *hubloov1.Project
}

// Events returns the durable events of the update in the order to journal them: the project
// before the git state that names it.
func (u Update) Events() []*hubloov1.Event {
	var events []*hubloov1.Event
	if u.Project != nil {
		events = append(events, &hubloov1.Event{Change: &hubloov1.Event_Project{Project: u.Project}})
	}
	return append(events, &hubloov1.Event{Change: &hubloov1.Event_Git{Git: u.Git}})
}

// Tracker follows the git state of the folder each session works in and attaches the session to
// the project of that folder. It reads the state again after each change of the git directories,
// when poked, when a command that changes git is observed, and at least every DefaultRefresh,
// and sends an Update only when the state changed.
type Tracker interface {
	// Track follows the git state of a session of the user in folder, the folder its agent works
	// in now as the executor reports it; tracking it again with another folder moves it there,
	// since an agent may create a worktree and move into it. The first state follows as an
	// Update. A folder whose state cannot be read yet is followed all the same, its state sent
	// once it can be read; Track fails only once the Tracker or its Watcher is closed. Every call
	// is scoped to the user: a session of another user is not tracked.
	Track(ctx context.Context, userID, sessionID, folder string) error
	// Untrack stops following a session. Once it returns, no Update of the session follows: it
	// waits for an Update of the session being delivered, so it must not be called while holding
	// anything a subscriber may wait for, nor from a subscriber of the same session.
	Untrack(userID, sessionID string)
	// Poke reads the git state of a session again at once, after an action of its agent that may
	// have changed something. It does nothing for a session not tracked.
	Poke(userID, sessionID string)
	// Observe tells the Tracker a shell command the agent of a session ran, once it has run, and
	// returns what it may have changed: the git state is read again at once when it may have.
	Observe(userID, sessionID, command string) Reaction
	// State returns the last git state sent for a session, and false before the first one.
	State(userID, sessionID string) (*hubloov1.GitState, bool)
	// Subscribe calls fn with every Update, in order for each session, until unsubscribe is
	// called. fn must not call Close, which waits for it, nor Untrack for the session of the
	// Update.
	Subscribe(fn func(Update)) (unsubscribe func())
	// Close stops following every session and waits until the following has stopped.
	Close() error
}

// Clock makes tickers; the system clock outside the tests.
type Clock interface {
	// NewTicker returns a Ticker that ticks every d.
	NewTicker(d time.Duration) Ticker
}

// Ticker ticks at a steady pace until stopped.
type Ticker interface {
	// C delivers the ticks.
	C() <-chan time.Time
	// Stop stops the ticks.
	Stop()
}

type systemClock struct{}

// SystemClock returns the clock of the system.
func SystemClock() Clock { return systemClock{} }

func (systemClock) NewTicker(d time.Duration) Ticker { return systemTicker{time.NewTicker(d)} }

type systemTicker struct{ t *time.Ticker }

func (s systemTicker) C() <-chan time.Time { return s.t.C }

func (s systemTicker) Stop() { s.t.Stop() }

// TrackerOptions tune a Tracker.
type TrackerOptions struct {
	// Clock is SystemClock when nil.
	Clock Clock
	// Refresh is DefaultRefresh when zero.
	Refresh time.Duration
}

type tracker struct {
	repo     workspace.GitRepository
	watcher  workspace.Watcher
	projects ProjectRepository
	log      zerolog.Logger
	opts     TrackerOptions

	ctx    context.Context
	cancel context.CancelFunc
	wg     sync.WaitGroup

	mu sync.Mutex
	// sessions are keyed by user and session.
	sessions    map[key]*tracked
	subscribers map[int]func(Update)
	nextID      int
	closed      bool
}

// NewTracker returns a Tracker reading the git states through repo, told of their changes by
// watcher, whose changes it consumes, and keeping the projects in projects.
func NewTracker(repo workspace.GitRepository, watcher workspace.Watcher, projects ProjectRepository, log zerolog.Logger) Tracker {
	return NewTrackerWithOptions(repo, watcher, projects, log, TrackerOptions{})
}

// NewTrackerWithOptions is NewTracker with the clock and the timing of opts.
func NewTrackerWithOptions(repo workspace.GitRepository, watcher workspace.Watcher, projects ProjectRepository, log zerolog.Logger, opts TrackerOptions) Tracker {
	if opts.Clock == nil {
		opts.Clock = SystemClock()
	}
	if opts.Refresh <= 0 {
		opts.Refresh = DefaultRefresh
	}
	ctx, cancel := context.WithCancel(context.Background())
	t := &tracker{
		repo:        repo,
		watcher:     watcher,
		projects:    projects,
		log:         log,
		opts:        opts,
		ctx:         ctx,
		cancel:      cancel,
		sessions:    map[key]*tracked{},
		subscribers: map[int]func(Update){},
	}
	t.wg.Go(t.dispatch)
	return t
}

// key names a session of a user.
type key struct{ userID, sessionID string }

// tracked is a tracked session and the goroutine that follows it.
type tracked struct {
	key
	wake   chan struct{}
	cancel context.CancelFunc
	log    zerolog.Logger

	mu     sync.Mutex
	folder string
	last   *hubloov1.GitState
	// publishing holds an update checked as current until it is delivered, so that Untrack
	// returns only once it is, and no update of the session follows.
	publishing sync.Mutex
	// observed is the state the Watcher delivered for folder, used by the next read instead of
	// running git again; nil when the next read runs git.
	observed *workspace.State

	// project is the project last found, owned by the goroutine.
	project *hubloov1.Project
}

// signal asks the goroutine of the session to read the state again; it never waits.
func (s *tracked) signal() {
	select {
	case s.wake <- struct{}{}:
	default:
		// A wake is already waiting: it reads the state after this one too.
	}
}

func (s *tracked) currentFolder() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.folder
}

// next returns the folder to read and the state the Watcher delivered for it, if any.
func (s *tracked) next() (string, *workspace.State) {
	s.mu.Lock()
	defer s.mu.Unlock()
	observed := s.observed
	s.observed = nil
	return s.folder, observed
}

// observe keeps the state the Watcher delivered for dir when the session is still there, and
// tells whether it is.
func (s *tracked) observe(dir string, st workspace.State) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.folder != dir {
		return false
	}
	s.observed = &st
	return true
}

// forget drops the state the Watcher delivered, so that the next read runs git.
func (s *tracked) forget() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.observed = nil
}

func (t *tracker) Track(ctx context.Context, userID, sessionID, folder string) error {
	folder = filepath.Clean(folder)
	k := key{userID, sessionID}
	t.mu.Lock()
	if t.closed {
		t.mu.Unlock()
		return ErrTrackerClosed
	}
	if s, ok := t.sessions[k]; ok && s.currentFolder() == folder {
		t.mu.Unlock()
		s.forget()
		s.signal()
		return nil
	}
	t.mu.Unlock()
	// git runs without the lock, so that a slow repository holds back no other session.
	if _, err := t.watcher.Watch(ctx, folder); errors.Is(err, workspace.ErrWatcherClosed) {
		return fmt.Errorf("watch %s: %w", folder, err)
	} else if err != nil {
		// The folder is followed all the same: its state is read again until it can be.
		t.log.Debug().Err(err).Str("session_id", sessionID).Msg("read the git state of a new folder")
	}
	t.mu.Lock()
	if t.closed {
		t.mu.Unlock()
		t.watcher.Unwatch(folder)
		return ErrTrackerClosed
	}
	s, ok := t.sessions[k]
	previous := ""
	if ok {
		s.mu.Lock()
		previous, s.folder, s.observed = s.folder, folder, nil
		s.mu.Unlock()
	} else {
		s = t.start(k, folder)
	}
	t.mu.Unlock()
	// Each Track watches its folder once; the folder it replaces, maybe the same when two calls
	// raced, is unwatched once.
	if previous != "" {
		t.watcher.Unwatch(previous)
	}
	s.signal()
	return nil
}

// start follows a new session; it runs under the lock.
func (t *tracker) start(k key, folder string) *tracked {
	ctx, cancel := context.WithCancel(t.ctx)
	s := &tracked{
		key:    k,
		wake:   make(chan struct{}, 1),
		cancel: cancel,
		folder: folder,
		log:    t.log.With().Str("session_id", k.sessionID).Logger(),
	}
	t.sessions[k] = s
	ticker := t.opts.Clock.NewTicker(t.opts.Refresh)
	t.wg.Go(func() { t.follow(ctx, s, ticker) })
	return s
}

func (t *tracker) Untrack(userID, sessionID string) {
	t.mu.Lock()
	s, ok := t.sessions[key{userID, sessionID}]
	delete(t.sessions, key{userID, sessionID})
	t.mu.Unlock()
	if !ok {
		return
	}
	s.cancel()
	t.watcher.Unwatch(s.currentFolder())
	// An update of the session checked as current before it left is delivered before Untrack
	// returns; the later ones see that it left.
	s.publishing.Lock()
	defer s.publishing.Unlock()
}

func (t *tracker) Poke(userID, sessionID string) {
	if s, ok := t.session(userID, sessionID); ok {
		// git runs again: the poke tells that something changed since the Watcher looked.
		s.forget()
		s.signal()
	}
}

func (t *tracker) Observe(userID, sessionID, command string) Reaction {
	r := Classify(command)
	if r.Git {
		t.Poke(userID, sessionID)
	}
	return r
}

func (t *tracker) session(userID, sessionID string) (*tracked, bool) {
	t.mu.Lock()
	defer t.mu.Unlock()
	s, ok := t.sessions[key{userID, sessionID}]
	return s, ok
}

func (t *tracker) State(userID, sessionID string) (*hubloov1.GitState, bool) {
	s, ok := t.session(userID, sessionID)
	if !ok {
		return nil, false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.last == nil {
		return nil, false
	}
	return proto.CloneOf(s.last), true
}

func (t *tracker) Subscribe(fn func(Update)) func() {
	t.mu.Lock()
	defer t.mu.Unlock()
	id := t.nextID
	t.nextID++
	t.subscribers[id] = fn
	return func() {
		t.mu.Lock()
		defer t.mu.Unlock()
		delete(t.subscribers, id)
	}
}

func (t *tracker) Close() error {
	t.mu.Lock()
	if t.closed {
		t.mu.Unlock()
		return nil
	}
	t.closed = true
	sessions := t.sessions
	t.sessions = map[key]*tracked{}
	t.mu.Unlock()
	t.cancel()
	t.wg.Wait()
	for _, s := range sessions {
		t.watcher.Unwatch(s.currentFolder())
	}
	return nil
}

// dispatch wakes the sessions of each folder whose git state changed.
func (t *tracker) dispatch() {
	for {
		select {
		case <-t.ctx.Done():
			return
		case change, ok := <-t.watcher.Changes():
			if !ok {
				return
			}
			t.mu.Lock()
			for _, s := range t.sessions {
				if s.observe(change.Dir, change.State) {
					s.signal()
				}
			}
			t.mu.Unlock()
		}
	}
}

// follow reads the state of a session when woken, and every Refresh.
func (t *tracker) follow(ctx context.Context, s *tracked, ticker Ticker) {
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-s.wake:
		case <-ticker.C():
		}
		t.refresh(ctx, s)
	}
}

// refresh reads the git state of a session, or takes the one the Watcher delivered, and sends it
// when it changed. A failure keeps the last state, until the next read; a folder that no longer
// exists is outside any repository.
func (t *tracker) refresh(ctx context.Context, s *tracked) {
	folder, observed := s.next()
	var st workspace.State
	if observed != nil {
		st = *observed
	} else if read, err := t.repo.State(ctx, folder); err == nil {
		st = read
	} else if !errors.Is(err, workspace.ErrDirectoryNotFound) {
		t.warn(ctx, s, err, "read the git state")
		return
	}
	var err error
	next := &hubloov1.GitState{SessionId: s.sessionID, Cwd: folder}
	var found *hubloov1.Project
	if p, ok := Of(st); ok {
		if err := t.fill(ctx, next, st); err != nil {
			t.warn(ctx, s, err, "read the commits")
			return
		}
		// The project is found last: once found, nothing stops the update that announces it.
		if found, err = t.attach(ctx, s, p); err != nil {
			t.warn(ctx, s, err, "find the project")
			return
		}
		next.ProjectId = s.project.GetId()
	} else {
		s.project = nil
	}
	s.mu.Lock()
	same := proto.Equal(next, s.last)
	if !same {
		s.last = next
	}
	s.mu.Unlock()
	if same && found == nil {
		return
	}
	t.publish(s, Update{UserID: s.userID, SessionID: s.sessionID, Git: proto.CloneOf(next), Project: found})
}

// attach finds the project of p for the session when it is not the one it already has, and
// returns it when it was created.
func (t *tracker) attach(ctx context.Context, s *tracked, p *hubloov1.Project) (*hubloov1.Project, error) {
	if known := s.project; known != nil && known.GetRemote() == p.GetRemote() &&
		(p.GetRemote() != "" || known.GetFolder() == p.GetFolder()) {
		return nil, nil
	}
	created, err := t.projects.Ensure(ctx, s.userID, p)
	if err != nil {
		return nil, fmt.Errorf("ensure the project: %w", err)
	}
	s.project = p
	if !created {
		return nil, nil
	}
	return proto.CloneOf(p), nil
}

// fill sets in g the git state st and the commits of its branch: those not in the default branch
// of origin or, without one, not in the upstream, or the history of HEAD without either.
func (t *tracker) fill(ctx context.Context, g *hubloov1.GitState, st workspace.State) error {
	g.IsRepo = true
	g.Root = st.Root
	g.Branch = st.Branch
	g.Detached = st.Detached
	g.Head = st.Head
	g.Worktree = st.Worktree
	g.Upstream = st.Upstream
	g.Ahead = clamp(st.Ahead)
	g.Behind = clamp(st.Behind)
	g.Added = clamp(st.Added)
	g.Removed = clamp(st.Removed)
	g.DefaultBranch = st.DefaultBranch
	base := st.Upstream
	if st.DefaultBranch != "" {
		base = "refs/remotes/origin/" + st.DefaultBranch
	}
	// One commit past the bound tells whether the branch goes beyond it.
	commits, err := t.repo.Commits(ctx, g.GetCwd(), base, countedCommits+1)
	if errors.Is(err, workspace.ErrUnknownRevision) && base != "" {
		// The upstream branch was deleted, after a merge for one.
		commits, err = t.repo.Commits(ctx, g.GetCwd(), "", countedCommits+1)
	}
	if err != nil {
		return fmt.Errorf("read the commits: %w", err)
	}
	g.CommitCountTruncated = len(commits) > countedCommits
	g.CommitCount = clamp(min(len(commits), countedCommits))
	for _, c := range commits[:min(len(commits), shownCommits)] {
		g.Commits = append(g.Commits, &hubloov1.GitCommit{
			Sha: c.SHA, ShortSha: c.ShortSHA, Subject: c.Subject, Time: timestamppb.New(c.Time),
		})
	}
	return nil
}

// publish delivers an update of s while s is still the tracked session: a session untracked, or
// tracked again with a new goroutine, sends nothing more from the old one.
func (t *tracker) publish(s *tracked, u Update) {
	s.publishing.Lock()
	defer s.publishing.Unlock()
	t.mu.Lock()
	if t.sessions[s.key] != s {
		t.mu.Unlock()
		return
	}
	subscribers := make([]func(Update), 0, len(t.subscribers))
	for _, fn := range t.subscribers {
		subscribers = append(subscribers, fn)
	}
	t.mu.Unlock()
	for _, fn := range subscribers {
		fn(u)
	}
}

func (t *tracker) warn(ctx context.Context, s *tracked, err error, doing string) {
	if ctx.Err() == nil {
		s.log.Warn().Err(err).Msg(doing)
	}
}

// clamp turns a count into the int32 of the protocol, which no repository exceeds.
func clamp(n int) int32 {
	return int32(min(n, int(^uint32(0)>>1))) //nolint:gosec // bounded just before
}
