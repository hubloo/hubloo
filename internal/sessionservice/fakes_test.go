package sessionservice_test

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/bus/memory"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/session"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/sessionservice"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
	"github.com/hubloo/hubloo/internal/user"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

// waitFor bounds every wait of the tests: a test that waits that long has failed.
const waitFor = 5 * time.Second

var errBoom = errors.New("boom")

// fakeExecutor starts fakeRuns and keeps them, in the order they started.
type fakeExecutor struct {
	mu       sync.Mutex
	runs     []*fakeRun
	specs    []executor.Spec
	startErr error
	newIDErr error
	ids      int
	// sendErr is the error the next runs answer every message with.
	sendErr error
	// gate, when set, holds every message of the next runs until it is closed.
	gate    chan struct{}
	started chan *fakeRun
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

func (e *fakeExecutor) Start(_ context.Context, spec executor.Spec) (executor.Run, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.startErr != nil {
		return nil, e.startErr
	}
	r := &fakeRun{updates: make(chan executor.Update, 64), sendErr: e.sendErr, gate: e.gate}
	e.runs = append(e.runs, r)
	e.specs = append(e.specs, spec)
	e.started <- r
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

// sent is a message a fakeRun was given.
type sent struct {
	id, text string
	now      bool
}

// answer is an answer a fakeRun was given.
type answer struct {
	requestID     string
	allow, always bool
	message       string
}

// fakeRun records the commands it gets; the test produces its updates.
type fakeRun struct {
	mu         sync.Mutex
	sends      []sent
	answers    []answer
	interrupts int
	models     []string
	efforts    []string
	modes      []string
	sendErr    error
	answerErr  error
	commandErr error
	stopErr    error
	stopHangs  bool
	gate       chan struct{}
	updates    chan executor.Update
	closeOnce  sync.Once
}

func (r *fakeRun) Send(_ context.Context, id, text string, now bool) error {
	if r.gate != nil {
		<-r.gate
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.sendErr != nil {
		return r.sendErr
	}
	r.sends = append(r.sends, sent{id: id, text: text, now: now})
	return nil
}

func (r *fakeRun) Interrupt(context.Context) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.interrupts++
	return r.commandErr
}

func (r *fakeRun) Answer(_ context.Context, requestID string, allow, always bool, message string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.answerErr != nil {
		return r.answerErr
	}
	r.answers = append(r.answers, answer{requestID: requestID, allow: allow, always: always, message: message})
	return nil
}

func (r *fakeRun) SetModel(_ context.Context, model string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.models = append(r.models, model)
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
	err, hangs := r.stopErr, r.stopHangs
	r.mu.Unlock()
	if err != nil || hangs {
		return err
	}
	r.exit(executor.ExitStopped)
	return nil
}

// emit produces updates.
func (r *fakeRun) emit(updates ...executor.Update) {
	for _, u := range updates {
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

// env is a session service over a database of its own, a memory bus and a fake executor.
type env struct {
	db      *sql.DB
	service sessionservice.SessionService
	updater interface {
		SetTitle(ctx context.Context, userID, sessionID, title string) error
		Complete(ctx context.Context, userID, sessionID, summary string) error
	}
	exec     *fakeExecutor
	bus      bus.Bus
	sub      bus.Subscription
	sessions session.SessionRepository
	users    user.UserRepository
	watcher  *fakeWatcher
	owner    string
	created  int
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
	users := usersqlite.New(db)
	owner, err := users.EnsureDefault(t.Context())
	require.NoError(t, err)
	b := memory.New(memory.Buffer)
	sub := b.Subscribe(owner.ID)
	t.Cleanup(sub.Close)
	exec := newFakeExecutor()
	watcher := &fakeWatcher{live: map[string]bool{}}
	s := storesqlite.New(db)
	svc := sessionservice.NewSessionService(s, b, sessionsqlite.New(db), itemsqlite.New(db), users,
		executor.NewRegistry([]executor.Executor{exec}), m, watcher, log)
	t.Cleanup(func() {
		ctx, cancel := context.WithTimeout(context.Background(), waitFor)
		defer cancel()
		_ = svc.Shutdown(ctx)
	})
	return &env{
		db: db, service: svc, updater: sessionservice.NewSessionUpdater(s, b), exec: exec, bus: b, sub: sub,
		sessions: sessionsqlite.New(db), users: users, owner: owner.ID, watcher: watcher,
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
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: "/work", Text: "hello", ClientMessageId: clientMessageID,
		Settings: &hubloov1.SessionSettings{Model: "opus", Env: map[string]string{"ANTHROPIC_API_KEY": "sk-secret"}},
	})
	require.NoError(t, err)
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
