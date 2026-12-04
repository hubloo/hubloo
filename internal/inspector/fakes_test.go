package inspector_test

import (
	"context"
	"errors"
	"maps"
	"regexp"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/encoding/prototext"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/bus/memory"
	"github.com/hubloo/hubloo/internal/connector"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/event"
	eventsqlite "github.com/hubloo/hubloo/internal/event/sqlite"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/inspector"
	inspectorsqlite "github.com/hubloo/hubloo/internal/inspector/sqlite"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/builtin"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/store"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/internal/worksite"
)

var (
	epoch   = time.Date(2026, 11, 30, 10, 0, 0, 0, time.UTC)
	errBoom = errors.New("boom")
)

// blocker holds the calls that reach it until it is released, and tells when one arrived.
type blocker struct {
	arrived chan struct{}
	release chan struct{}
}

func newBlocker() *blocker {
	return &blocker{arrived: make(chan struct{}, 1), release: make(chan struct{})}
}

// hold holds a call until the blocker is released; a nil blocker holds nothing.
func (b *blocker) hold() {
	if b == nil {
		return
	}
	select {
	case b.arrived <- struct{}{}:
	default:
	}
	<-b.release
}

// reached waits for a call to arrive.
func (b *blocker) reached(t *testing.T) {
	t.Helper()
	select {
	case <-b.arrived:
	case <-time.After(5 * time.Second):
		t.Fatal("no call arrived")
	}
}

// fakeTracker records what the inspector asks of it; the test sends its updates.
type fakeTracker struct {
	mu        sync.Mutex
	tracked   map[string]string
	tracks    int
	untracked []string
	pokes     []string
	observed  []string
	reaction  project.Reaction
	trackErr  error
	// onTrack runs at the start of each Track, before it records the folder.
	onTrack func()
	fn      func(project.Update)
}

func newFakeTracker() *fakeTracker {
	return &fakeTracker{tracked: map[string]string{}}
}

func (t *fakeTracker) Track(_ context.Context, _, sessionID, folder string) error {
	t.mu.Lock()
	onTrack := t.onTrack
	t.mu.Unlock()
	if onTrack != nil {
		onTrack()
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.trackErr != nil {
		return t.trackErr
	}
	t.tracks++
	t.tracked[sessionID] = folder
	return nil
}

func (t *fakeTracker) Untrack(_, sessionID string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	delete(t.tracked, sessionID)
	t.untracked = append(t.untracked, sessionID)
}

func (t *fakeTracker) Poke(_, sessionID string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.pokes = append(t.pokes, sessionID)
}

func (t *fakeTracker) Observe(_, _, command string) project.Reaction {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.observed = append(t.observed, command)
	return t.reaction
}

func (t *fakeTracker) State(string, string) (*hubloov1.GitState, bool) { return nil, false }

func (t *fakeTracker) Subscribe(fn func(project.Update)) func() {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.fn = fn
	return func() {
		t.mu.Lock()
		defer t.mu.Unlock()
		t.fn = nil
	}
}

func (t *fakeTracker) Close() error { return nil }

// send gives the subscriber an update, as the tracker does on its goroutine.
func (t *fakeTracker) send(u project.Update) {
	t.mu.Lock()
	fn := t.fn
	t.mu.Unlock()
	if fn != nil {
		fn(u)
	}
}

func (t *fakeTracker) snapshot() (pokes, observed []string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	return slices.Clone(t.pokes), slices.Clone(t.observed)
}

// fakePoller records the targets the inspector watches; the test sends their updates.
type fakePoller struct {
	mu        sync.Mutex
	watched   map[connector.Target]bool
	watches   []connector.Target
	unwatched []connector.Target
	focus     map[connector.Target]bool
	pokes     []connector.Target
	watchErr  error
	fn        func(connector.Update)
}

func newFakePoller() *fakePoller {
	return &fakePoller{watched: map[connector.Target]bool{}, focus: map[connector.Target]bool{}}
}

func (p *fakePoller) Watch(target connector.Target) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.watchErr != nil {
		return p.watchErr
	}
	p.watched[target] = true
	p.watches = append(p.watches, target)
	return nil
}

func (p *fakePoller) Unwatch(target connector.Target) {
	p.mu.Lock()
	defer p.mu.Unlock()
	delete(p.watched, target)
	p.unwatched = append(p.unwatched, target)
}

func (p *fakePoller) SetFocus(target connector.Target, focused bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.focus[target] = focused
}

func (p *fakePoller) Poke(target connector.Target) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.pokes = append(p.pokes, target)
}

func (p *fakePoller) Subscribe(fn func(connector.Update)) func() {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.fn = fn
	return func() {
		p.mu.Lock()
		defer p.mu.Unlock()
		p.fn = nil
	}
}

func (p *fakePoller) Close() {}

// send gives the subscriber an update, as the poller does on the goroutine of the target.
func (p *fakePoller) send(u connector.Update) {
	p.mu.Lock()
	fn := p.fn
	p.mu.Unlock()
	if fn != nil {
		fn(u)
	}
}

func (p *fakePoller) state() (watched []connector.Target, watches, unwatched, pokes int) {
	p.mu.Lock()
	defer p.mu.Unlock()
	for target := range p.watched {
		watched = append(watched, target)
	}
	return watched, len(p.watches), len(p.unwatched), len(p.pokes)
}

func (p *fakePoller) focused(target connector.Target) bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.focus[target]
}

// fakeActivity is the activity of the worksites of colony: the test says what runs in each, and
// the subscriber hears of it at once, as on the goroutine of the activity.
type fakeActivity struct {
	mu      sync.Mutex
	watched map[string]int
	runs    map[string][]worksite.Run
	fn      func(string)
}

func newFakeActivity() *fakeActivity {
	return &fakeActivity{watched: map[string]int{}, runs: map[string][]worksite.Run{}}
}

func (*fakeActivity) Name() string { return "colony" }

func (a *fakeActivity) Watch(name string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.watched[name]++
}

func (a *fakeActivity) Unwatch(name string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.watched[name]--; a.watched[name] <= 0 {
		delete(a.watched, name)
	}
}

func (a *fakeActivity) Of(name string) worksite.SiteActivity {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.watched[name] == 0 {
		return worksite.SiteActivity{}
	}
	return worksite.SiteActivity{Runs: slices.Clone(a.runs[name])}
}

func (a *fakeActivity) Subscribe(fn func(string)) func() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.fn = fn
	return func() {
		a.mu.Lock()
		defer a.mu.Unlock()
		a.fn = nil
	}
}

// run makes the worksite name run runs, and tells the subscriber when it is watched.
func (a *fakeActivity) run(name string, runs ...worksite.Run) {
	a.mu.Lock()
	a.runs[name] = runs
	fn := a.fn
	if a.watched[name] == 0 {
		fn = nil
	}
	a.mu.Unlock()
	if fn != nil {
		fn(name)
	}
}

// watching returns how many times each worksite is watched.
func (a *fakeActivity) watching() map[string]int {
	a.mu.Lock()
	defer a.mu.Unlock()
	return maps.Clone(a.watched)
}

// fakeGitHub is a connector of github.com reading pull requests and checks. The poller of the
// tests never calls it; the last look of the inspector at a branch it leaves gets pr and counts
// its reads.
type fakeGitHub struct {
	mu    sync.Mutex
	pr    *connector.PullRequest
	err   error
	reads int
	block *blocker
}

func (g *fakeGitHub) answer(pr *connector.PullRequest, err error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.pr, g.err = pr, err
}

func (g *fakeGitHub) looks() int {
	g.mu.Lock()
	defer g.mu.Unlock()
	return g.reads
}

func (*fakeGitHub) ID() connector.ID { return "github" }
func (*fakeGitHub) Name() string     { return "GitHub" }
func (*fakeGitHub) Hosts() []string  { return []string{"github.com"} }
func (*fakeGitHub) Auth() connector.AuthMethod {
	return connector.DeviceFlow{Key: "github"}
}

func (*fakeGitHub) Capabilities() []connector.Capability {
	return []connector.Capability{connector.CapabilityPullRequests, connector.CapabilityChecks}
}

func (g *fakeGitHub) ForBranch(context.Context, connector.Credential, connector.RepoRef, string) (*connector.PullRequest, error) {
	g.mu.Lock()
	block := g.block
	g.mu.Unlock()
	block.hold()
	g.mu.Lock()
	defer g.mu.Unlock()
	g.reads++
	return g.pr, g.err
}

func (*fakeGitHub) ForCommit(context.Context, connector.Credential, connector.RepoRef, string) (connector.CheckSummary, error) {
	return connector.CheckSummary{}, nil
}

// fakeGitLab serves gitlab.com without pull requests.
type fakeGitLab struct{}

func (fakeGitLab) ID() connector.ID                     { return "gitlab" }
func (fakeGitLab) Name() string                         { return "GitLab" }
func (fakeGitLab) Hosts() []string                      { return []string{"gitlab.com"} }
func (fakeGitLab) Auth() connector.AuthMethod           { return connector.DeviceFlow{Key: "gitlab"} }
func (fakeGitLab) Capabilities() []connector.Capability { return nil }

// fakeProjects holds the projects the test gives it.
type fakeProjects struct {
	mu       sync.Mutex
	projects map[string]*hubloov1.Project
	gets     int
	block    *blocker
}

func (p *fakeProjects) Ensure(context.Context, string, *hubloov1.Project) (bool, error) {
	return false, nil
}

func (p *fakeProjects) Get(_ context.Context, _, projectID string) (*hubloov1.Project, error) {
	p.mu.Lock()
	block := p.block
	p.mu.Unlock()
	block.hold()
	p.mu.Lock()
	defer p.mu.Unlock()
	p.gets++
	got, ok := p.projects[projectID]
	if !ok {
		return nil, project.ErrNotFound
	}
	return got, nil
}

func (p *fakeProjects) List(context.Context, string) ([]*hubloov1.Project, error) { return nil, nil }

// failingStore fails the units of work while fail is set.
type failingStore struct {
	store.Store
	mu   sync.Mutex
	fail bool
	// block holds the units of work until released.
	block *blocker
}

func (s *failingStore) WithTx(ctx context.Context, fn func(ctx context.Context, tx store.Tx) error) error {
	s.mu.Lock()
	fail, block := s.fail, s.block
	s.mu.Unlock()
	block.hold()
	if fail {
		return errBoom
	}
	return s.Store.WithTx(ctx, fn) //nolint:wrapcheck // the store under test
}

func (s *failingStore) setFail(fail bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.fail = fail
}

// failingLimits is a LimitRepository that fails while told to.
type failingLimits struct {
	inspector.LimitRepository
	mu   sync.Mutex
	fail bool
}

func (l *failingLimits) Get(ctx context.Context, userID, account string) ([]executor.Limit, error) {
	if l.failing() {
		return nil, errBoom
	}
	return l.LimitRepository.Get(ctx, userID, account) //nolint:wrapcheck // the repository under test
}

func (l *failingLimits) Put(ctx context.Context, userID, account string, limits []executor.Limit) error {
	if l.failing() {
		return errBoom
	}
	return l.LimitRepository.Put(ctx, userID, account, limits) //nolint:wrapcheck // the repository under test
}

func (l *failingLimits) failing() bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.fail
}

func (l *failingLimits) setFail(fail bool) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.fail = fail
}

// fakeConversations is a history.Source that describes the conversations it was given, fails on
// those it was told to, and records those asked for; it reads no entries.
type fakeConversations struct {
	history.Source
	mu        sync.Mutex
	convs     map[string]history.Conversation
	failing   map[string]bool
	requested []string
}

func (c *fakeConversations) Get(_ context.Context, id string) (history.Conversation, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.requested = append(c.requested, id)
	if c.failing[id] {
		return history.Conversation{}, errBoom
	}
	conv, ok := c.convs[id]
	if !ok {
		return history.Conversation{}, history.ErrConversationNotFound
	}
	return conv, nil
}

func (c *fakeConversations) put(conv history.Conversation) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.convs[conv.ID] = conv
}

// asked returns the identifiers of the conversations asked for so far.
func (c *fakeConversations) asked() []string {
	c.mu.Lock()
	defer c.mu.Unlock()
	return slices.Clone(c.requested)
}

// fail makes the description of a conversation fail.
func (c *fakeConversations) fail(id string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.failing[id] = true
}

// actor is a block whose one action, push, the test counts.
type actor struct {
	mu     sync.Mutex
	pushes int
	block  *blocker
}

func (*actor) ID() string                    { return "actor" }
func (*actor) Order() int32                  { return 1 }
func (*actor) Requires() []module.Capability { return nil }
func (a *actor) Compute(context.Context, module.Input) (*hubloov1.View, error) {
	a.mu.Lock()
	block := a.block
	a.mu.Unlock()
	block.hold()
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.pushes == 0 {
		return nil, nil
	}
	return &hubloov1.View{}, nil
}

func (a *actor) Action(_ context.Context, _ module.Input, actionID string) error {
	if actionID != "push" {
		return module.ErrActionNotFound
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	a.pushes++
	return nil
}

// env is an inspector over the built-in modules, fake sources and a database of its own.
type env struct {
	inspector inspector.Inspector
	tracker   *fakeTracker
	poller    *fakePoller
	activity  *fakeActivity
	projects  *fakeProjects
	store     *failingStore
	events    event.EventLog
	sub       bus.Subscription
	actor     *actor
	github    *fakeGitHub
	limits    *failingLimits
	// conversations are those the executor keeps outside the service.
	conversations *fakeConversations
	owner         string
	// restart returns a new inspector over the same sources and database, as after a restart.
	restart func() inspector.Inspector

	mu  sync.Mutex
	now time.Time
}

func newEnv(t *testing.T) *env {
	t.Helper()
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	b := memory.New(memory.Buffer)
	sub := b.Subscribe(owner.ID)
	t.Cleanup(sub.Close)
	a := &actor{}
	registry, err := module.NewRegistry(module.RegistryParams{Blocks: []module.Block{
		builtin.NewContext(), builtin.NewLimits(), builtin.NewAgents(), builtin.NewBackground(),
		builtin.NewTasks(), builtin.NewGit(), builtin.NewWorksite(), builtin.NewCI(), builtin.NewCommits(), a,
	}})
	require.NoError(t, err)
	e := &env{
		tracker: newFakeTracker(), poller: newFakePoller(), activity: newFakeActivity(),
		projects: &fakeProjects{projects: map[string]*hubloov1.Project{}},
		store:    &failingStore{Store: storesqlite.New(db, zerolog.Nop())}, events: eventsqlite.New(db), sub: sub,
		actor: a, github: &fakeGitHub{}, limits: &failingLimits{LimitRepository: inspectorsqlite.New(db)},
		conversations: &fakeConversations{convs: map[string]history.Conversation{}, failing: map[string]bool{}},
		owner:         owner.ID, now: epoch,
	}
	e.restart = func() inspector.Inspector {
		i := inspector.NewInspectorWithClock(module.NewRunner(registry), e.tracker, e.poller, e.activity,
			connector.NewRegistry(e.github, fakeGitLab{}), e.projects, e.limits, inspector.NewAccounts("/Users/me", ""), e.conversations, e.store, b,
			zerolog.Nop(), e.clock)
		t.Cleanup(i.Close)
		return i
	}
	e.inspector = e.restart()
	return e
}

func (e *env) clock() time.Time {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.now
}

func (e *env) advance(d time.Duration) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.now = e.now.Add(d)
}

// follow follows a session working in /work with the settings given.
func (e *env) follow(t *testing.T, sessionID string, settings *hubloov1.SessionSettings) {
	t.Helper()
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, &hubloov1.Session{
		Id: sessionID, Cwd: "/work", Settings: settings,
	}))
}

// journal returns the events journaled so far.
func (e *env) journal(t *testing.T) []*hubloov1.Event {
	t.Helper()
	events, err := e.events.After(t.Context(), e.owner, 0, 0)
	require.NoError(t, err)
	return events
}

// module returns the last state journaled of a module of a session, nil when none was.
func (e *env) module(t *testing.T, sessionID, moduleID string) *hubloov1.ModuleState {
	t.Helper()
	var last *hubloov1.ModuleState
	for _, ev := range e.journal(t) {
		if m := ev.GetModule(); m.GetSessionId() == sessionID && m.GetModuleId() == moduleID {
			last = m
		}
	}
	return last
}

// spaces are the runs of spaces prototext writes, whose width it chooses at random.
var spaces = regexp.MustCompile(`:?\s+`)

// shown returns the text of the view of a module of a session, its fields written name:value and
// separated by one space; empty when it shows nothing.
func (e *env) shown(t *testing.T, sessionID, moduleID string) string {
	t.Helper()
	v := e.module(t, sessionID, moduleID).GetView()
	if v == nil {
		return ""
	}
	text := prototext.Format(v)
	return strings.TrimSpace(spaces.ReplaceAllStringFunc(text, func(run string) string {
		if strings.HasPrefix(run, ":") {
			return ":"
		}
		return " "
	}))
}

// published returns the events published on the bus so far.
func (e *env) published() []*hubloov1.Event {
	var out []*hubloov1.Event
	for {
		select {
		case f := <-e.sub.Frames():
			out = append(out, f.GetEvent())
		default:
			return out
		}
	}
}
