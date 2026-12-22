package taskrunservice_test

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/bus/memory"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/inspector"
	"github.com/hubloo/hubloo/internal/session"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/store"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
	"github.com/hubloo/hubloo/internal/task/osfs"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskrun/runtools"
	"github.com/hubloo/hubloo/internal/taskrunservice"
	"github.com/hubloo/hubloo/internal/taskservice"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/internal/worksite"
	worksitefolder "github.com/hubloo/hubloo/internal/worksite/folder"
)

const (
	todo    = hubloov1.TaskStatus_TASK_STATUS_TODO
	running = hubloov1.TaskStatus_TASK_STATUS_RUNNING
	blocked = hubloov1.TaskStatus_TASK_STATUS_BLOCKED
	review  = hubloov1.TaskStatus_TASK_STATUS_REVIEW
	done    = hubloov1.TaskStatus_TASK_STATUS_DONE

	goes   = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_RUNNING
	paused = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_PAUSED
	ended  = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_ENDED

	agents = hubloov1.TaskExecutionMode_TASK_EXECUTION_MODE_AGENTS
	inChat = hubloov1.TaskExecutionMode_TASK_EXECUTION_MODE_CHAT

	chat         = hubloov1.TaskRole_TASK_ROLE_CHAT
	panel        = hubloov1.TaskRole_TASK_ROLE_PANEL
	orchestrator = hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR
	worker       = hubloov1.TaskRole_TASK_ROLE_WORKER
	reviewer     = hubloov1.TaskRole_TASK_ROLE_REVIEWER

	// question is what an agent asks as it blocks its task.
	question = "Which name does the route take?"

	starting = hubloov1.SessionState_SESSION_STATE_STARTING
	working  = hubloov1.SessionState_SESSION_STATE_WORKING
	waiting  = hubloov1.SessionState_SESSION_STATE_WAITING
	failed   = hubloov1.SessionState_SESSION_STATE_FAILED
)

// waitFor bounds every wait of the tests: a test that waits that long has failed.
const waitFor = 10 * time.Second

var errBoom = errors.New("boom")

// message is one a session was given.
type message struct{ to, from, id, text string }

// fakeSessions opens the sessions of the executions in the repository, without any agent: the tests say
// what each does.
type fakeSessions struct {
	sessionservice.SessionService
	t       *testing.T
	repo    session.SessionRepository
	bus     bus.Bus
	folders sessionservice.TaskFolders

	mu     sync.Mutex
	opened []sessionservice.TaskSession
	// byCommand holds the session each command opened.
	byCommand map[string]string
	told      []message
	// queued are the messages still in the queue of their agent, by identifier.
	queued map[string]bool
	// openErr and tellErr fail the next calls of the same name.
	openErr, tellErr     error
	interrupted, stopped []string
	withdrawn, archived  []string
	// placing are closed once the site of a session is prepared, and instructions what it says to its
	// agent, by session.
	placing      map[string]chan struct{}
	instructions map[string]string
	// behind counts the sites being prepared.
	behind sync.WaitGroup
}

// changed publishes a session as the service of the sessions does.
func (f *fakeSessions) changed(userID, sessionID string) {
	s, err := f.repo.Get(context.Background(), userID, sessionID)
	if err != nil {
		return
	}
	f.bus.Publish(userID, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: &hubloov1.Event{
		Change: &hubloov1.Event_Session{Session: session.Redact(s)},
	}}})
}

func (f *fakeSessions) OpenForTask(ctx context.Context, userID string, o sessionservice.TaskSession) (*hubloov1.Session, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.openErr != nil {
		return nil, f.openErr
	}
	if known := f.byCommand[o.CommandID]; known != "" {
		return f.repo.Get(ctx, userID, known)
	}
	settings := o.Settings
	if o.From != "" {
		source, err := f.repo.Get(ctx, userID, o.From)
		if err != nil {
			return nil, err
		}
		settings = source.GetSettings()
	}
	s := &hubloov1.Session{Title: o.Title, Cwd: o.Cwd, State: starting, Settings: settings, TaskId: o.TaskID, TaskRole: o.Role}
	if err := f.repo.Create(ctx, userID, s); err != nil {
		return nil, err
	}
	f.opened, f.byCommand[o.CommandID] = append(f.opened, o), s.GetId()
	done := make(chan struct{})
	f.placing[s.GetId()] = done
	// The site is prepared behind the answer.
	f.behind.Go(func() {
		defer close(done)
		assert.NoError(f.t, f.place(context.WithoutCancel(ctx), userID, s.GetId()))
	})
	return s, nil
}

// place gives a session the site its task has for it.
func (f *fakeSessions) place(ctx context.Context, userID, sessionID string) error {
	s, err := f.repo.Get(ctx, userID, sessionID)
	if err != nil {
		return err
	}
	placed, ours, err := f.folders.Place(ctx, userID, s, worksite.Request{Name: sessionID, Folder: s.GetCwd()})
	if err != nil || !ours {
		return err
	}
	f.mu.Lock()
	f.instructions[sessionID] = placed.Site.Instructions
	f.mu.Unlock()
	if placed.Site.Provider == "" {
		return nil
	}
	s.Worksite = &hubloov1.Worksite{
		Provider: placed.Site.Provider, Name: placed.Site.Name, Repository: placed.Site.Repository, Dir: placed.Site.Dir, Branch: placed.Site.Branch,
	}
	return f.repo.Update(ctx, userID, s)
}

func (f *fakeSessions) WaitPlaced(ctx context.Context, sessionID string) error {
	f.mu.Lock()
	placing := f.placing[sessionID]
	f.mu.Unlock()
	if placing == nil {
		return nil
	}
	select {
	case <-placing:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (f *fakeSessions) Tell(ctx context.Context, userID, sessionID string, m *hubloov1.UserMessage) error {
	if err := f.WaitPlaced(ctx, sessionID); err != nil {
		return err
	}
	f.mu.Lock()
	if f.tellErr != nil {
		err := f.tellErr
		f.tellErr = nil
		f.mu.Unlock()
		return err
	}
	// As the service of the sessions, it gives a message once.
	if !slices.ContainsFunc(f.told, func(t message) bool { return t.id == m.GetClientMessageId() }) {
		f.told = append(f.told, message{to: sessionID, from: m.GetSender().GetName(), id: m.GetClientMessageId(), text: m.GetText()})
	}
	f.mu.Unlock()
	return f.set(ctx, userID, sessionID, working)
}

func (f *fakeSessions) set(ctx context.Context, userID, sessionID string, state hubloov1.SessionState) error {
	s, err := f.repo.Get(ctx, userID, sessionID)
	if err != nil {
		return err
	}
	s.State = state
	// An agent that rests does since long before the test.
	if err := f.repo.UpdateAt(ctx, userID, s, time.Now().Add(-time.Hour)); err != nil {
		return err
	}
	f.changed(userID, sessionID)
	return nil
}

func (f *fakeSessions) Get(ctx context.Context, userID, sessionID string) (*hubloov1.Session, error) {
	return f.repo.Get(ctx, userID, sessionID)
}

func (f *fakeSessions) Withdraw(_ context.Context, _ string, req *hubloov1.WithdrawMessageRequest) (bool, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if !f.queued[req.GetClientMessageId()] {
		return false, nil
	}
	f.withdrawn = append(f.withdrawn, req.GetClientMessageId())
	return true, nil
}

func (f *fakeSessions) Interrupt(ctx context.Context, userID string, req *hubloov1.InterruptSessionRequest) error {
	f.mu.Lock()
	f.interrupted = append(f.interrupted, req.GetSessionId())
	f.mu.Unlock()
	return f.set(ctx, userID, req.GetSessionId(), waiting)
}

func (f *fakeSessions) Stop(ctx context.Context, userID string, req *hubloov1.StopSessionRequest) error {
	f.mu.Lock()
	f.stopped = append(f.stopped, req.GetSessionId())
	f.mu.Unlock()
	return f.set(ctx, userID, req.GetSessionId(), waiting)
}

func (f *fakeSessions) ArchiveAutomatically(ctx context.Context, userID, sessionID string) error {
	s, err := f.repo.Get(ctx, userID, sessionID)
	if err != nil {
		return err
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	f.archived = append(f.archived, sessionID)
	s.Archived = true
	return f.repo.Update(ctx, userID, s)
}

// fakeInspector sees the pull requests a test sets merge.
type fakeInspector struct {
	inspector.Inspector
	mu     sync.Mutex
	merged func(userID, sessionID string)
	pulls  map[string]*hubloov1.PullRequest
	// behind are the sessions whose agent has work under way in the background.
	behind map[string]bool
}

func (f *fakeInspector) WorksBehind(sessionID string) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.behind[sessionID]
}

func (f *fakeInspector) OnMerged(fn func(userID, sessionID string)) { f.merged = fn }

func (f *fakeInspector) PullRequest(sessionID string) *hubloov1.PullRequest {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.pulls[sessionID]
}

// environments is a provider of sites on branches of their own, for the folders under served.
type environments struct {
	mu     sync.Mutex
	served string
	// failing refuses every site.
	failing  bool
	made     []string
	released []string
}

func (p *environments) Name() string { return "colony" }

func (p *environments) Offer(context.Context, string) (worksite.Offer, error) {
	return worksite.Offer{}, worksite.ErrNotServed
}

// site makes the site named name of the repository whose folder is folder.
func (p *environments) site(name, folder string) (worksite.Site, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.served == "" || !strings.HasPrefix(folder, p.served) {
		return worksite.Site{}, worksite.ErrNotServed
	}
	if p.failing {
		return worksite.Site{}, errBoom
	}
	p.made = append(p.made, name)
	return worksite.Site{
		Provider: "colony", Name: name, Repository: "acme/" + filepath.Base(folder), Dir: "/envs/" + name, Branch: "colony/" + name,
		FromSource: true,
	}, nil
}

func (p *environments) Open(_ context.Context, req worksite.Request) (worksite.Site, error) {
	return p.site(req.Name, req.Folder)
}

func (p *environments) Reopen(_ context.Context, site worksite.Site, _ worksite.Request) (worksite.Site, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.failing {
		return worksite.Site{}, errBoom
	}
	return site, nil
}

func (p *environments) Branch(_ context.Context, source worksite.Site, req worksite.Request) (worksite.Site, error) {
	s, err := p.site(req.Name, req.Folder)
	s.Repository = source.Repository
	return s, err
}

func (p *environments) Release(_ context.Context, site worksite.Site, _ bool) (worksite.Site, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.released = append(p.released, site.Name)
	return site, nil
}

// harness is the service of the executions on a database, its sessions played by the test.
type harness struct {
	t     *testing.T
	db    *sql.DB
	store store.Store
	bus   bus.Bus
	owner string
	space string

	tasks  taskservice.TaskService
	runs   taskrunservice.TaskRunService
	agents runtools.Execution
	// byUser is what the chats of the user change the tasks through.
	byUser   taskservice.Agents
	sessions *fakeSessions
	insp     *fakeInspector
	colony   *environments
	repo     session.SessionRepository
}

// setUp starts the service on an empty database. The folders of the projects are under the root it
// makes, which Colony serves.
func setUp(t *testing.T) *harness {
	t.Helper()
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	h := &harness{t: t, db: db, owner: owner.ID, colony: &environments{served: "/work"}, repo: sessionsqlite.New(db)}
	h.start()
	space, err := h.tasks.CreateSpace(t.Context(), h.owner, &hubloov1.CreateSpaceRequest{Name: "Home"})
	require.NoError(t, err)
	h.space = space.GetId()
	return h
}

// start starts the service, again after stop.
func (h *harness) start() {
	h.t.Helper()
	h.bus = memory.New(memory.Buffer)
	h.store = storesqlite.New(h.db, zerolog.Nop())
	engine := taskrunservice.NewEngine(h.store, h.bus)
	sites := worksite.NewSites(worksitefolder.New(), []worksite.Provider{h.colony})
	h.insp = &fakeInspector{pulls: map[string]*hubloov1.PullRequest{}, behind: map[string]bool{}}
	before := h.sessions
	h.sessions = &fakeSessions{
		t: h.t, repo: h.repo, bus: h.bus, folders: taskrunservice.NewFolders(engine, sites), byCommand: map[string]string{}, queued: map[string]bool{},
		placing: map[string]chan struct{}{}, instructions: map[string]string{},
	}
	if before != nil {
		h.sessions.opened, h.sessions.byCommand, h.sessions.told = before.opened, before.byCommand, before.told
	}
	h.agents = taskrunservice.NewAgents(engine)
	files := osfs.New(h.t.TempDir())
	h.tasks = taskservice.New(fxtest.NewLifecycle(h.t), h.store, h.bus, files, chats{}, zerolog.Nop())
	h.byUser = taskrunservice.ForUser(taskservice.NewAgents(h.store, h.bus, files, nil, zerolog.Nop()), engine)
	h.runs = taskrunservice.New(engine, h.tasks, h.sessions, h.insp, sites, usersqlite.New(h.db), zerolog.New(zerolog.NewTestWriter(h.t)))
	require.NoError(h.t, h.runs.Resume(h.t.Context()))
	runs, sessions := h.runs, h.sessions
	h.t.Cleanup(func() {
		assert.NoError(h.t, runs.Shutdown(context.Background()))
		sessions.behind.Wait()
	})
}

func (h *harness) stop() {
	h.t.Helper()
	require.NoError(h.t, h.runs.Shutdown(h.t.Context()))
	h.sessions.behind.Wait()
}

// chats leave the sessions of the tasks deleted alone.
type chats struct{}

func (chats) Unlink(context.Context, store.Tx, string, []string) ([]string, []*hubloov1.Event, error) {
	return nil, nil, nil
}

func (chats) StopBehind(string, []string) {}

// create creates a task under parent, about the folder of a project, none when it is empty, that waits
// for others.
func (h *harness) create(parent, title, project string, waits ...string) string {
	h.t.Helper()
	made, err := h.tasks.CreateTask(h.t.Context(), h.owner, &hubloov1.CreateTaskRequest{SpaceId: h.space, ParentId: parent, Title: title})
	require.NoError(h.t, err)
	req := &hubloov1.UpdateTaskRequest{TaskId: made.GetId(), Waits: &hubloov1.TaskWaits{TaskIds: waits}}
	if project != "" {
		req.Folders = &hubloov1.TaskFolders{Folders: []*hubloov1.TaskFolder{
			{Name: filepath.Base(project), Path: project, Remote: "github.com/acme/" + filepath.Base(project)},
		}}
	}
	_, err = h.tasks.UpdateTask(h.t.Context(), h.owner, req)
	require.NoError(h.t, err)
	return made.GetId()
}

// launch starts the execution of a task, and returns its driver once it had its first message.
func (h *harness) launch(taskID string, mode hubloov1.TaskExecutionMode) string {
	h.t.Helper()
	it, err := h.runs.Start(h.t.Context(), h.owner, &hubloov1.StartExecutionRequest{
		TaskId: taskID, Mode: mode, Settings: &hubloov1.SessionSettings{Model: "opus", ArchiveOnMerge: true},
	})
	require.NoError(h.t, err)
	require.Equal(h.t, running, it.GetStatus())
	require.Equal(h.t, goes, it.GetExecution().GetState())
	driver := it.GetExecution().GetSessionId()
	require.NotEmpty(h.t, driver)
	h.hears(driver, "The user launched the execution", "they ask you to push the branch of the task")
	return driver
}

// hears waits for a session to be given a message that holds each of parts, and returns the first.
func (h *harness) hears(sessionID string, parts ...string) message {
	h.t.Helper()
	var found message
	require.Eventually(h.t, func() bool {
		h.sessions.mu.Lock()
		defer h.sessions.mu.Unlock()
		for _, m := range h.sessions.told {
			if m.to == sessionID && !slices.ContainsFunc(parts, func(part string) bool { return !strings.Contains(m.text, part) }) {
				found = m
				return true
			}
		}
		return false
	}, waitFor, time.Millisecond, "%s never heard %q", sessionID, parts)
	return found
}

// heard counts the messages a session was given that hold part.
func (h *harness) heard(sessionID, part string) int {
	h.sessions.mu.Lock()
	defer h.sessions.mu.Unlock()
	count := 0
	for _, m := range h.sessions.told {
		if m.to == sessionID && strings.Contains(m.text, part) {
			count++
		}
	}
	return count
}

// get returns a task as the app shows it.
func (h *harness) get(taskID string) *hubloov1.Task {
	h.t.Helper()
	page, err := h.tasks.GetTask(h.t.Context(), h.owner, taskID)
	require.NoError(h.t, err)
	return page.GetTask()
}

// becomes waits for a task to take a status.
func (h *harness) becomes(taskID string, status hubloov1.TaskStatus) {
	h.t.Helper()
	require.Eventually(h.t, func() bool { return h.get(taskID).GetStatus() == status }, waitFor, time.Millisecond,
		"%s is not %s", h.get(taskID).GetTitle(), status)
}

// does has the driver start sub-tasks, and returns the session of each once its agent is told what to do.
func (h *harness) does(driver string, taskIDs ...string) []string {
	h.t.Helper()
	starts := make([]runtools.Start, len(taskIDs))
	for i, id := range taskIDs {
		starts[i] = runtools.Start{TaskID: id}
	}
	_, err := h.agents.StartSubtasks(h.t.Context(), h.owner, driver, starts)
	require.NoError(h.t, err)
	sessions := make([]string, len(taskIDs))
	for i, id := range taskIDs {
		require.Eventually(h.t, func() bool {
			sessions[i] = h.executions(h.get(id).GetParentId())[0].Part(id).SessionID
			return sessions[i] != ""
		}, waitFor, time.Millisecond)
		h.hears(sessions[i], "Do the sub-task")
	}
	return sessions
}

// says sets what an agent does, and tells it.
func (h *harness) says(sessionID string, state hubloov1.SessionState) {
	h.t.Helper()
	require.NoError(h.t, h.sessions.set(h.t.Context(), h.owner, sessionID, state))
}

// records adds a pull request to a task.
func (h *harness) records(taskID, repository string, number int32) string {
	h.t.Helper()
	url := pullOf(repository, number)
	require.NoError(h.t, h.store.WithTx(h.t.Context(), func(ctx context.Context, tx store.Tx) error {
		return tx.Tasks().PutPullRequest(ctx, h.owner, taskID, &hubloov1.TaskPullRequest{Repository: repository, Number: number, Url: url})
	}))
	return url
}

// pullOf is the address of a pull request.
func pullOf(repository string, number int32) string {
	return fmt.Sprintf("https://github.com/%s/pull/%d", repository, number)
}

// set gives a task a status by hand.
func (h *harness) set(taskID string, status hubloov1.TaskStatus) *hubloov1.Task {
	h.t.Helper()
	it, err := h.runs.UpdateTask(h.t.Context(), h.owner, &hubloov1.UpdateTaskRequest{TaskId: taskID, Status: &status})
	require.NoError(h.t, err)
	return it
}

// executions returns the executions of a task, the latest first.
func (h *harness) executions(taskID string) (held []*taskrun.Execution) {
	h.t.Helper()
	require.NoError(h.t, h.store.Read(h.t.Context(), func(ctx context.Context, tx store.Tx) (err error) {
		held, err = tx.Executions().OfTask(ctx, h.owner, taskID)
		return err
	}))
	return held
}

// refuses checks that an agent was refused in words that hold part.
func refuses(t *testing.T, err error, part string) {
	t.Helper()
	var refused taskrun.RefusedError
	require.ErrorAs(t, err, &refused)
	assert.Contains(t, refused.Why, part)
}

// criterion adds a criterion to a task.
func (h *harness) criterion(taskID, text string) string {
	h.t.Helper()
	c, err := h.tasks.AddCriterion(h.t.Context(), h.owner, &hubloov1.AddCriterionRequest{TaskId: taskID, Text: text})
	require.NoError(h.t, err)
	return c.GetId()
}

// meets ticks a criterion.
func (h *harness) meets(taskID, criterionID string) {
	h.t.Helper()
	_, err := h.tasks.UpdateCriterion(h.t.Context(), h.owner, &hubloov1.UpdateCriterionRequest{
		TaskId: taskID, CriterionId: criterionID, Done: proto.Bool(true),
	})
	require.NoError(h.t, err)
}
