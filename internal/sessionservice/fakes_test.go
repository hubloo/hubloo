package sessionservice_test

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/bus/memory"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/identity"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	menusqlite "github.com/hubloo/hubloo/internal/menu/sqlite"
	"github.com/hubloo/hubloo/internal/serverkey"
	serverkeyfile "github.com/hubloo/hubloo/internal/serverkey/file"
	"github.com/hubloo/hubloo/internal/session"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/store"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
	"github.com/hubloo/hubloo/internal/user"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/internal/worksite"
	workspacemocks "github.com/hubloo/hubloo/internal/workspace/mocks"
)

// waitFor bounds every wait of the tests: a test that waits that long has failed.
const waitFor = 5 * time.Second

// work is the folder the sessions of the tests run in: one that exists on every machine, named as
// the service names it, through its symbolic links.
var work = func() string {
	dir, err := filepath.EvalSymlinks("/tmp")
	if err != nil {
		panic(err)
	}
	return dir
}()

var errBoom = errors.New("boom")

// fakeExecutor starts fakeRuns and keeps them, in the order they started.
type fakeExecutor struct {
	mu       sync.Mutex
	runs     []*fakeRun
	specs    []executor.Spec
	startErr error
	newIDErr error
	// bare starts runs with none of the capabilities.
	bare bool
	// forkID is the session the forks of the next runs give.
	forkID string
	ids    int
	// sendErr is the error the next runs answer every message with.
	sendErr error
	// gate, when set, holds every message of the next runs until it is closed.
	gate chan struct{}
	// command is the slash command the next runs list; review when empty.
	command string
	// defaultModel and defaultEffort are what the next runs started with none apply.
	defaultModel, defaultEffort string
	// menuGate, when set, holds the menus of the next runs until it is closed.
	menuGate chan struct{}
	started  chan *fakeRun
	// agent is how the executor describes its agent, and describeErr why it cannot.
	agent       string
	describeErr error
	// described, when set, gets a value each time the executor describes its agent, as each
	// request for a menu does before it looks for one.
	described chan struct{}
	// startGate, when set, holds every start until it is closed or the context of the start is
	// done; entered, when set, gets a value each time a start reaches it.
	startGate chan struct{}
	entered   chan struct{}
}

func (e *fakeExecutor) Describe(context.Context) (string, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.described != nil {
		e.described <- struct{}{}
	}
	return e.agent, e.describeErr
}

func (e *fakeExecutor) describeAs(agent string, err error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.agent, e.describeErr = agent, err
}

func newFakeExecutor() *fakeExecutor {
	return &fakeExecutor{started: make(chan *fakeRun, 16)}
}

func (e *fakeExecutor) Kind() string { return sessionservice.DefaultKind }

func (e *fakeExecutor) NewSessionID() (string, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.newIDErr != nil {
		return "", e.newIDErr
	}
	e.ids++
	return fmt.Sprintf("00000000-0000-4000-8000-%012d", e.ids), nil
}

func (e *fakeExecutor) Start(ctx context.Context, spec executor.Spec) (executor.Run, error) {
	e.mu.Lock()
	gate, entered := e.startGate, e.entered
	e.mu.Unlock()
	if entered != nil {
		entered <- struct{}{}
	}
	if gate != nil {
		select {
		case <-gate:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.startErr != nil {
		return nil, e.startErr
	}
	r := &fakeRun{
		updates: make(chan executor.Update, 64), sendErr: e.sendErr, gate: e.gate, menuGate: e.menuGate, forkID: e.forkID,
		command: e.command,
	}
	if spec.Settings.GetModel() == "" {
		r.defaultModel = e.defaultModel
	}
	if spec.Settings.GetEffort() == "" {
		r.runningEffort = e.defaultEffort
		if spec.Settings.GetModel() == "" {
			r.defaultEffort = e.defaultEffort
		}
	}
	e.runs = append(e.runs, r)
	e.specs = append(e.specs, spec)
	e.started <- r
	if e.bare {
		return bareRun{r}, nil
	}
	return r, nil
}

func (e *fakeExecutor) failStarts(err error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.startErr = err
}

func (e *fakeExecutor) spec(i int) executor.Spec {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.specs[i]
}

func (e *fakeExecutor) count() int {
	e.mu.Lock()
	defer e.mu.Unlock()
	return len(e.runs)
}

// next waits for the next run to start.
func (e *fakeExecutor) next(t *testing.T) *fakeRun {
	t.Helper()
	select {
	case r := <-e.started:
		return r
	case <-time.After(waitFor):
		t.Fatal("no run started")
		return nil
	}
}

// bareRun is a run with none of the capabilities.
type bareRun struct{ executor.Run }

// sent is a message a fakeRun was given.
type sent struct {
	id, text string
	images   []executor.Image
	now      bool
	// again tells that the message was given again, under an identifier of its own.
	again bool
	// continued tells that it is no message, but the request to go on with a cut turn.
	continued bool
}

// fakeRun records the commands it gets; the test produces its updates.
type fakeRun struct {
	mu         sync.Mutex
	sends      []sent
	answers    []executor.Answer
	interrupts int
	// queuedAtStops are the messages each interrupt named as queued, and sentNow the messages
	// sent now.
	queuedAtStops [][]string
	sentNow       []string
	models        []string
	efforts       []string
	modes         []string
	sendErr       error
	answerErr     error
	commandErr    error
	stopErr       error
	stopHangs     bool
	// stopExit, when set, is how the run ends when it is stopped, instead of stopped.
	stopExit *executor.Exited
	// stopUpdates are what the run produces as it is stopped, before it ends.
	stopUpdates []executor.Update
	stops       int
	gate        chan struct{}
	// capabilityErr is what the capabilities of the run answer; forkID is the session a fork gives.
	capabilityErr error
	forkID        string
	rewinds       []string
	// rewindTail are the items the interrupted turn still gives before a rewind is done.
	rewindTail            []*hubloov1.Item
	rewindRestoresNothing bool
	// rewindDropped are the queued messages the agent says the rewind dropped.
	rewindDropped []string
	// rewindExits ends the run instead of saying the rewind is done.
	rewindExits bool
	// withdrawals are the messages taken back, and taken those the agent took before; itemIDs the
	// items of the messages of the user emitted, by their identifier.
	withdrawals []string
	taken       map[string]bool
	itemIDs     map[string]string
	// onFork runs while the agent forks, before the fork is answered.
	onFork func(forkID string)
	// onStop runs as the run is told to stop its turn: by an interrupt, a send now, a message sent
	// now or a rewind.
	onStop func()
	// menuGate, when set, holds the menus until it is closed.
	menuGate chan struct{}
	// command is the slash command the run lists; review when empty.
	command string
	// defaultModel and defaultEffort are what the run applies, having been given neither, and
	// runningEffort the effort it applies, having been given none.
	defaultModel, defaultEffort, runningEffort string
	updates                                    chan executor.Update
	closeOnce                                  sync.Once
}

func (r *fakeRun) Send(_ context.Context, id, text string, images []executor.Image, now bool) error {
	if now {
		r.stopping()
	}
	if r.gate != nil {
		<-r.gate
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.sendErr != nil {
		return r.sendErr
	}
	r.sends = append(r.sends, sent{id: id, text: text, images: images, now: now})
	return nil
}

func (r *fakeRun) SendAgain(_ context.Context, id, text string, images []executor.Image) error {
	if r.gate != nil {
		<-r.gate
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.sendErr != nil {
		return r.sendErr
	}
	r.sends = append(r.sends, sent{id: id, text: text, images: images, again: true})
	return nil
}

func (r *fakeRun) Continue(context.Context) error {
	if r.gate != nil {
		<-r.gate
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.sendErr != nil {
		return r.sendErr
	}
	r.sends = append(r.sends, sent{continued: true})
	return nil
}

// stopping runs onStop, as the run is told to stop its turn.
func (r *fakeRun) stopping() {
	r.mu.Lock()
	onStop := r.onStop
	r.mu.Unlock()
	if onStop != nil {
		onStop()
	}
}

func (r *fakeRun) Interrupt(_ context.Context, queued []string) error {
	r.stopping()
	r.mu.Lock()
	defer r.mu.Unlock()
	r.interrupts++
	r.queuedAtStops = append(r.queuedAtStops, queued)
	return r.commandErr
}

func (r *fakeRun) SendNow(_ context.Context, clientMessageID string) error {
	r.stopping()
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.commandErr != nil {
		return r.commandErr
	}
	r.sentNow = append(r.sentNow, clientMessageID)
	return nil
}

func (r *fakeRun) Answer(_ context.Context, answer executor.Answer) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.answerErr != nil {
		return r.answerErr
	}
	r.answers = append(r.answers, answer)
	return nil
}

func (r *fakeRun) SetModel(_ context.Context, model string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.models = append(r.models, model)
	if model == "" {
		return executor.ErrUnsupported
	}
	return r.commandErr
}

func (r *fakeRun) SetEffort(_ context.Context, effort string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.efforts = append(r.efforts, effort)
	return executor.ErrUnsupported
}

func (r *fakeRun) SetPermissionMode(_ context.Context, mode string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.modes = append(r.modes, mode)
	return r.commandErr
}

// Stop ends the run as the executors do: an Exited, then the end of the updates.
func (r *fakeRun) Stop(context.Context) error {
	r.mu.Lock()
	r.stops++
	err, hangs, exit, updates := r.stopErr, r.stopHangs, r.stopExit, r.stopUpdates
	r.mu.Unlock()
	if err != nil || hangs {
		return err
	}
	r.emit(updates...)
	if exit != nil {
		r.exitWith(*exit)
		return nil
	}
	r.exit(executor.ExitStopped)
	return nil
}

// emit produces updates.
func (r *fakeRun) emit(updates ...executor.Update) {
	for _, u := range updates {
		if up, ok := u.(executor.ItemUpserted); ok && up.Item.GetUserMessage() != nil {
			r.mu.Lock()
			if r.itemIDs == nil {
				r.itemIDs = map[string]string{}
			}
			r.itemIDs[up.Item.GetUserMessage().GetClientMessageId()] = up.Item.GetId()
			r.mu.Unlock()
		}
		r.updates <- u
	}
}

// exit ends the run with reason.
func (r *fakeRun) exit(reason string) {
	r.exitWith(executor.Exited{Reason: reason})
}

// exitWith ends the run with exited.
func (r *fakeRun) exitWith(exited executor.Exited) {
	r.closeOnce.Do(func() {
		r.updates <- exited
		close(r.updates)
	})
}

// vanish ends the updates without an Exited, as a run whose updates stop short.
func (r *fakeRun) vanish() {
	r.closeOnce.Do(func() { close(r.updates) })
}

func (r *fakeRun) Updates() <-chan executor.Update { return r.updates }

func (r *fakeRun) Models(ctx context.Context) (*hubloov1.ListModelsResponse, error) {
	if err := r.waitMenus(ctx); err != nil {
		return nil, err
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.capabilityErr != nil {
		return nil, r.capabilityErr
	}
	return &hubloov1.ListModelsResponse{
		Models:       []*hubloov1.Model{{Id: "opus"}, {Id: "sonnet"}},
		DefaultModel: r.defaultModel, DefaultEffort: r.defaultEffort, RunningEffort: r.runningEffort,
	}, nil
}

func (r *fakeRun) Commands(ctx context.Context) ([]*hubloov1.Command, error) {
	if err := r.waitMenus(ctx); err != nil {
		return nil, err
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	name := r.command
	if name == "" {
		name = "review"
	}
	return []*hubloov1.Command{{Name: name}}, r.capabilityErr
}

// waitMenus waits for the gate of the menus, when there is one.
func (r *fakeRun) waitMenus(ctx context.Context) error {
	r.mu.Lock()
	gate := r.menuGate
	r.mu.Unlock()
	if gate == nil {
		return nil
	}
	select {
	case <-gate:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (r *fakeRun) Rewind(_ context.Context, clientMessageID string, mode hubloov1.RewindMode) (executor.RewindResult, error) {
	r.stopping()
	r.mu.Lock()
	defer r.mu.Unlock()
	r.rewinds = append(r.rewinds, clientMessageID+"/"+mode.String())
	result := executor.RewindResult{FilesChanged: []string{"main.go"}, Insertions: 3, Deletions: 1}
	if r.rewindRestoresNothing {
		result = executor.RewindResult{}
	}
	if r.capabilityErr != nil {
		return result, r.capabilityErr
	}
	// The executor says the conversation went back after the tail of the turn the rewind
	// interrupted, which the test gives first.
	if r.rewindExits {
		r.closeOnce.Do(func() {
			r.updates <- executor.Exited{Reason: executor.ExitLost}
			close(r.updates)
		})
		return result, nil
	}
	if mode != hubloov1.RewindMode_REWIND_MODE_CODE {
		for _, tail := range r.rewindTail {
			r.updates <- executor.ItemUpserted{Item: tail}
		}
		r.updates <- executor.Rewound{ClientMessageID: clientMessageID, Dropped: r.rewindDropped}
	}
	return result, nil
}

func (r *fakeRun) Withdraw(_ context.Context, clientMessageID string) (bool, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.capabilityErr != nil {
		return false, r.capabilityErr
	}
	if r.taken[clientMessageID] {
		return false, nil
	}
	r.withdrawals = append(r.withdrawals, clientMessageID)
	r.updates <- executor.Withdrawn{ClientMessageID: clientMessageID, ItemID: r.itemIDs[clientMessageID]}
	return true, nil
}

func (r *fakeRun) Fork(context.Context, string) (string, error) {
	r.mu.Lock()
	onFork := r.onFork
	r.mu.Unlock()
	if onFork != nil {
		onFork(r.forkID)
	}
	return r.forkID, r.capabilityErr
}

func (r *fakeRun) messages() []sent {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]sent(nil), r.sends...)
}

// fakeMachine answers one machine.
type fakeMachine struct{ err error }

func (m fakeMachine) Get(context.Context) (*hubloov1.Machine, error) {
	if m.err != nil {
		return nil, m.err
	}
	return &hubloov1.Machine{Id: "mch_test"}, nil
}

func (m fakeMachine) Prove(context.Context, []byte) ([]byte, error) { return nil, m.err }

// fakeWatcher tells the conversations written by another process by their path.
type fakeWatcher struct {
	mu   sync.Mutex
	live map[string]bool
}

func (w *fakeWatcher) Watch(context.Context) (<-chan history.Change, error) { return nil, nil }

func (w *fakeWatcher) IsLive(_ context.Context, conv history.Conversation) (bool, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.live[conv.Path], nil
}

func (w *fakeWatcher) set(path string, live bool) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.live[path] = live
}

// fakeInspector records the sessions it follows and the updates it is given.
type fakeInspector struct {
	mu        sync.Mutex
	followed  map[string]*hubloov1.Session
	follows   int
	unfollows []string
	updates   []executor.Update
	merged    func(userID, sessionID string)
	discard   func(ctx context.Context, userID, sessionID string) error
	followErr error
	pulls     map[string]*hubloov1.PullRequest
	// behind tells that the agents have work under way in the background.
	behind bool
	// followGate, when set, holds every follow until it is closed or the context of the follow is
	// done, as a tracker stuck on a folder or a repository; following counts the follows held, and
	// mostFollowing the most held at once.
	followGate    chan struct{}
	following     int
	mostFollowing int
	// followCtxErrs are the errors of the contexts of the follows given up.
	followCtxErrs []error
}

func newFakeInspector() *fakeInspector {
	return &fakeInspector{followed: map[string]*hubloov1.Session{}}
}

func (f *fakeInspector) Follow(ctx context.Context, _ string, s *hubloov1.Session) error {
	f.mu.Lock()
	gate := f.followGate
	if gate != nil {
		f.following++
		f.mostFollowing = max(f.mostFollowing, f.following)
	}
	f.mu.Unlock()
	if gate != nil {
		select {
		case <-gate:
		case <-ctx.Done():
		}
		f.mu.Lock()
		f.following--
		if err := ctx.Err(); err != nil {
			f.followCtxErrs = append(f.followCtxErrs, err)
			f.mu.Unlock()
			return err
		}
		f.mu.Unlock()
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	f.follows++
	f.followed[s.GetId()] = s
	return f.followErr
}

func (f *fakeInspector) Unfollow(sessionID string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	delete(f.followed, sessionID)
	f.unfollows = append(f.unfollows, sessionID)
}

func (f *fakeInspector) Apply(_ context.Context, _, _ string, update executor.Update) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.updates = append(f.updates, update)
}

// applied counts the updates the inspector was given.
func (f *fakeInspector) applied() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.updates)
}

func (f *fakeInspector) View(string, bool) {}

func (f *fakeInspector) WorksBehind(string) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.behind
}

func (f *fakeInspector) PullRequest(sessionID string) *hubloov1.PullRequest {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.pulls[sessionID]
}

// setPullRequest sets the pull request of the branch of a session.
func (f *fakeInspector) setPullRequest(sessionID string, pr *hubloov1.PullRequest) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.pulls == nil {
		f.pulls = map[string]*hubloov1.PullRequest{}
	}
	f.pulls[sessionID] = pr
}

func (f *fakeInspector) Action(context.Context, string, string, string, string) error { return nil }

func (f *fakeInspector) OnMerged(fn func(userID, sessionID string)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.merged = fn
}

func (f *fakeInspector) OnDiscard(fn func(ctx context.Context, userID, sessionID string) error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.discard = fn
}

func (f *fakeInspector) Close() {}

// discardSite discards the worksite a session kept, as the inspector does when the user asks it from
// the block of the worksite.
func (f *fakeInspector) discardSite(ctx context.Context, userID, sessionID string) error {
	f.mu.Lock()
	fn := f.discard
	f.mu.Unlock()
	return fn(ctx, userID, sessionID)
}

// session returns the session followed under an identifier, nil when it is not followed.
func (f *fakeInspector) session(sessionID string) *hubloov1.Session {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.followed[sessionID]
}

func (f *fakeInspector) given() []executor.Update {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]executor.Update(nil), f.updates...)
}

// merge says the pull request of a session merged, as the inspector does.
func (f *fakeInspector) merge(userID, sessionID string) {
	f.mu.Lock()
	fn := f.merged
	f.mu.Unlock()
	fn(userID, sessionID)
}

// env is a session service over a database of its own, a memory bus and a fake executor.
type env struct {
	db      *sql.DB
	service sessionservice.SessionService
	updater interface {
		SetTitle(ctx context.Context, userID, sessionID, title string) error
		Complete(ctx context.Context, userID, sessionID, summary string) error
	}
	exec      *fakeExecutor
	inspector *fakeInspector
	tracker   *fakeTracker
	// cards are the cards of the tools, which share their waits with the service.
	cards    card.Cards
	waits    *card.Waits
	git      *workspacemocks.GitRepository
	store    store.Store
	bus      bus.Bus
	sub      bus.Subscription
	sessions session.SessionRepository
	users    user.UserRepository
	watcher  *fakeWatcher
	// keys are the keys of the service, which the secrets are sealed for.
	keys   serverkey.ServerKey
	claims *fakeClaims
	tasks  *fakeTasks
	// taskFolders answers for the folders of the sessions of the tasks.
	taskFolders *fakeTaskFolders
	owner       string
	created     int
}

// fakeClaims records the conversations the service says it recorded, as user/conversation.
type fakeClaims struct {
	mu      sync.Mutex
	claimed []string
}

func (c *fakeClaims) Claimed(_ context.Context, userID, conversationID string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.claimed = append(c.claimed, userID+"/"+conversationID)
}

func (c *fakeClaims) all() []string {
	c.mu.Lock()
	defer c.mu.Unlock()
	return append([]string(nil), c.claimed...)
}

func newEnv(t *testing.T) *env {
	t.Helper()
	return newEnvWith(t, sqlitetest.Open(t), fakeMachine{})
}

func newEnvWith(t *testing.T, db *sql.DB, m fakeMachine) *env {
	t.Helper()
	return newEnvLogged(t, db, m, zerolog.Nop())
}

func newEnvLogged(t *testing.T, db *sql.DB, m fakeMachine, log zerolog.Logger) *env {
	t.Helper()
	return newEnvOn(t, db, m, log, newFakeSites())
}

// newEnvWithSites is newEnv whose sessions get their sites from sites.
func newEnvWithSites(t *testing.T, sites *fakeSites) *env {
	t.Helper()
	return newEnvOn(t, sqlitetest.Open(t), fakeMachine{}, zerolog.Nop(), sites)
}

func newEnvOn(t *testing.T, db *sql.DB, m fakeMachine, log zerolog.Logger, sites *fakeSites) *env {
	t.Helper()
	users := usersqlite.New(db)
	owner, err := users.EnsureDefault(t.Context())
	require.NoError(t, err)
	b := memory.New(memory.Buffer)
	sub := b.Subscribe(owner.ID)
	t.Cleanup(sub.Close)
	exec := newFakeExecutor()
	watcher := &fakeWatcher{live: map[string]bool{}}
	tracker := newFakeTracker()
	s := storesqlite.New(db, zerolog.Nop())
	insp := newFakeInspector()
	completions := sessionservice.NewCompletions()
	waits := card.NewWaits()
	git := workspacemocks.NewGitRepository(t)
	keys := serverkeyfile.New(filepath.Join(t.TempDir(), "signing-key.pem"), filepath.Join(t.TempDir(), "sealing-key.pem"))
	claims, tasks, taskFolders := &fakeClaims{}, &fakeTasks{}, &fakeTaskFolders{}
	svc := sessionservice.NewSessionService(s, b, sessionsqlite.New(db), itemsqlite.New(db, zerolog.Nop()), users,
		executor.NewRegistry([]executor.Executor{exec}), m, keys, watcher, insp, tracker, completions, waits, menusqlite.New(db),
		claims, sites, tasks, taskFolders, log)
	t.Cleanup(func() {
		ctx, cancel := context.WithTimeout(context.Background(), waitFor)
		defer cancel()
		_ = svc.Shutdown(ctx)
	})
	return &env{
		db: db, service: svc, updater: sessionservice.NewSessionUpdater(s, b, completions), exec: exec, inspector: insp, tracker: tracker,
		cards: sessionservice.NewCards(s, b, waits, git, log), waits: waits, git: git, store: s, bus: b, sub: sub,
		sessions: sessionsqlite.New(db), users: users, owner: owner.ID, watcher: watcher, keys: keys, claims: claims,
		tasks: tasks, taskFolders: taskFolders,
	}
}

// create creates a session with a first message and returns it with its run.
func (e *env) create(t *testing.T) (*hubloov1.Session, *fakeRun) {
	t.Helper()
	e.created++
	clientMessageID := "msg_1"
	if e.created > 1 {
		clientMessageID = fmt.Sprintf("msg_first_%d", e.created)
	}
	// The socket, the one way in that takes secrets in clear.
	s, err := e.service.Create(identity.WithLocal(t.Context()), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "hello", ClientMessageId: clientMessageID,
		Settings: &hubloov1.SessionSettings{Model: "opus", Env: map[string]string{"ANTHROPIC_API_KEY": "sk-secret"}},
	})
	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)
	return s, e.exec.next(t)
}

// frame waits for the next frame of the bus that matches.
func (e *env) frame(t *testing.T, match func(*hubloov1.ServerFrame) bool) *hubloov1.ServerFrame {
	t.Helper()
	deadline := time.After(waitFor)
	for {
		select {
		case f := <-e.sub.Frames():
			if match(f) {
				return f
			}
		case <-deadline:
			t.Fatal("no matching frame")
			return nil
		}
	}
}

// session waits until the stored session satisfies cond, and returns it.
func (e *env) session(t *testing.T, sessionID string, cond func(*hubloov1.Session) bool) *hubloov1.Session {
	t.Helper()
	var got *hubloov1.Session
	require.Eventually(t, func() bool {
		var err error
		got, err = e.service.Get(t.Context(), e.owner, sessionID)
		require.NoError(t, err)
		return cond(got)
	}, waitFor, time.Millisecond)
	return got
}

func inState(state hubloov1.SessionState) func(*hubloov1.Session) bool {
	return func(s *hubloov1.Session) bool { return s.GetState() == state }
}

// describedTimes waits until the executor has described its agent n times.
func (e *fakeExecutor) describedTimes(t *testing.T, n int) {
	t.Helper()
	for range n {
		select {
		case <-e.described:
		case <-time.After(waitFor):
			t.Fatal("the agent was not described")
		}
	}
}

// fakeSites gives the sessions the sites a test sets, as the providers of a machine do, and records
// what it is asked: the folder of each session unless a test says otherwise.
type fakeSites struct {
	mu sync.Mutex
	// open, reopen and branch answer the calls of the same name; the folder of the request when
	// nil.
	open   func(req worksite.Request) (worksite.Placed, error)
	reopen func(site worksite.Site, req worksite.Request) (worksite.Placed, error)
	branch func(source worksite.Site, req worksite.Request) (worksite.Placed, error)
	// openGate, when set, holds every Open until it is closed or the context of the Open is done;
	// opening gets a value as each Open reaches it.
	openGate, opening chan struct{}
	// releaseErr fails Release, which otherwise lets the site go on its branch released; keepErr
	// fails it unless it discards.
	releaseErr, keepErr error
	// released holds the sites let go, and opened the requests of Open, reopened the sites given
	// again.
	released, reopened []worksite.Site
	opened             []worksite.Request
	discarded          []bool
}

func newFakeSites() *fakeSites { return &fakeSites{} }

func (f *fakeSites) Open(ctx context.Context, req worksite.Request) (worksite.Placed, error) {
	f.mu.Lock()
	gate, opening := f.openGate, f.opening
	f.mu.Unlock()
	if gate != nil {
		opening <- struct{}{}
		select {
		case <-gate:
		case <-ctx.Done():
			return worksite.Placed{}, ctx.Err()
		}
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	f.opened = append(f.opened, req)
	if f.open != nil {
		return f.open(req)
	}
	return worksite.Placed{Site: worksite.Site{Dir: req.Folder}}, nil
}

func (f *fakeSites) Offers(context.Context, string) []worksite.Offer { return nil }

func (f *fakeSites) Reopen(_ context.Context, site worksite.Site, req worksite.Request) (worksite.Placed, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.reopened = append(f.reopened, site)
	if f.reopen != nil {
		return f.reopen(site, req)
	}
	return worksite.Placed{Site: site}, nil
}

func (f *fakeSites) Branch(_ context.Context, source worksite.Site, req worksite.Request) (worksite.Placed, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.branch != nil {
		return f.branch(source, req)
	}
	return worksite.Placed{Site: worksite.Site{Dir: req.Folder}}, nil
}

func (f *fakeSites) Release(_ context.Context, site worksite.Site, discard bool) (worksite.Site, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.released = append(f.released, site)
	f.discarded = append(f.discarded, discard)
	site.Branch = "feat/" + site.Name
	if f.keepErr != nil && !discard {
		return site, f.keepErr
	}
	return site, f.releaseErr
}

// set changes the fake under its lock.
func (f *fakeSites) set(change func(f *fakeSites)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	change(f)
}

// calls returns what the fake was asked so far.
func (f *fakeSites) calls() (opened []worksite.Request, reopened, released []worksite.Site) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.opened), slices.Clone(f.reopened), slices.Clone(f.released)
}
