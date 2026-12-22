package e2e_test

import (
	"context"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/tasktext"
	"github.com/hubloo/hubloo/internal/worksite"
	worksitefolder "github.com/hubloo/hubloo/internal/worksite/folder"
)

const (
	todo    = hubloov1.TaskStatus_TASK_STATUS_TODO
	running = hubloov1.TaskStatus_TASK_STATUS_RUNNING
	blocked = hubloov1.TaskStatus_TASK_STATUS_BLOCKED
	review  = hubloov1.TaskStatus_TASK_STATUS_REVIEW
	done    = hubloov1.TaskStatus_TASK_STATUS_DONE

	withAgents = hubloov1.TaskExecutionMode_TASK_EXECUTION_MODE_AGENTS
	inChat     = hubloov1.TaskExecutionMode_TASK_EXECUTION_MODE_CHAT

	orchestrator = hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR
	worker       = hubloov1.TaskRole_TASK_ROLE_WORKER
	reviewer     = hubloov1.TaskRole_TASK_ROLE_REVIEWER
)

// provider names the environments of the tests, never as Colony does: the inspector would follow the
// Colony of the machine for them.
const provider = "e2e"

// environments stand in for Colony: a site is an empty folder of root, on a branch that exists by its
// name alone.
type environments struct{ root string }

func (e environments) Name() string { return provider }

func (e environments) Offer(context.Context, string) (worksite.Offer, error) {
	return worksite.Offer{}, worksite.ErrNotServed
}

func (e environments) Open(_ context.Context, req worksite.Request) (worksite.Site, error) {
	dir := filepath.Join(e.root, req.Name)
	if err := os.Mkdir(dir, 0o700); err != nil {
		return worksite.Site{}, err
	}
	return worksite.Site{
		Provider: provider, Name: req.Name, Repository: "acme/" + filepath.Base(req.Folder), Dir: dir, Branch: provider + "/" + req.Name,
	}, nil
}

func (e environments) Reopen(_ context.Context, site worksite.Site, _ worksite.Request) (worksite.Site, error) {
	return site, nil
}

func (e environments) Branch(ctx context.Context, source worksite.Site, req worksite.Request) (worksite.Site, error) {
	site, err := e.Open(ctx, req)
	site.Repository, site.FromSource = source.Repository, true
	return site, err
}

func (e environments) Release(_ context.Context, site worksite.Site, _ bool) (worksite.Site, error) {
	return site, nil
}

// executions is a service whose tasks the fake agents execute.
type executions struct {
	*harness
	space string
	// work holds the folder of each project.
	work string
}

// newExecutions starts a service, its projects in the environments of Colony when inColony.
func newExecutions(t *testing.T, inColony bool) *executions {
	t.Helper()
	x := &executions{harness: newHarness(t), work: t.TempDir()}
	providers := []worksite.Provider{}
	if inColony {
		providers = append(providers, environments{root: t.TempDir()})
	}
	x.options = append(x.options, fx.Decorate(func(worksite.Sites) worksite.Sites {
		return worksite.NewSites(worksitefolder.New(), providers)
	}))
	x.start()
	space := &hubloov1.CreateSpaceResponse{}
	x.call(http.MethodPost, "/v1/spaces", &hubloov1.CreateSpaceRequest{Name: "Home"}, space)
	x.space = space.GetSpace().GetId()
	return x
}

// create creates a task under parent, about a project unless it is empty, that waits for others.
func (x *executions) create(parent, title, project string, waits ...string) string {
	x.t.Helper()
	made := &hubloov1.CreateTaskResponse{}
	x.call(http.MethodPost, "/v1/tasks", &hubloov1.CreateTaskRequest{SpaceId: x.space, ParentId: parent, Title: title}, made)
	req := &hubloov1.UpdateTaskRequest{Waits: &hubloov1.TaskWaits{TaskIds: waits}}
	if project != "" {
		folder := filepath.Join(x.work, project)
		require.NoError(x.t, os.MkdirAll(folder, 0o700))
		req.Folders = &hubloov1.TaskFolders{Folders: []*hubloov1.TaskFolder{{Name: project, Path: folder, Remote: "github.com/acme/" + project}}}
	}
	x.call(http.MethodPatch, "/v1/tasks/"+made.GetTask().GetId(), req, &hubloov1.UpdateTaskResponse{})
	return made.GetTask().GetId()
}

func (x *executions) get(taskID string) *hubloov1.Task {
	x.t.Helper()
	page := &hubloov1.GetTaskResponse{}
	x.call(http.MethodGet, "/v1/tasks/"+taskID, nil, page)
	return page.GetTask()
}

// becomes waits for a task to take a status, and returns it.
func (x *executions) becomes(taskID string, status hubloov1.TaskStatus) *hubloov1.Task {
	x.t.Helper()
	var it *hubloov1.Task
	require.Eventually(x.t, func() bool {
		it = x.get(taskID)
		return it.GetStatus() == status
	}, 3*timeout, 5*time.Millisecond, "%s does not become %s", taskID, status)
	return it
}

func (x *executions) launch(taskID string, mode hubloov1.TaskExecutionMode) *hubloov1.Task {
	x.t.Helper()
	started := &hubloov1.StartExecutionResponse{}
	x.call(http.MethodPost, "/v1/tasks/"+taskID+"/execution", &hubloov1.StartExecutionRequest{
		Mode: mode, Settings: &hubloov1.SessionSettings{Model: "opus", PermissionMode: "default"}, CommandId: "launch-" + taskID,
	}, started)
	require.Equal(x.t, running, started.GetTask().GetStatus())
	return started.GetTask()
}

// sessions returns the sessions of the executions, by their roles.
func (x *executions) sessions() map[hubloov1.TaskRole][]*hubloov1.Session {
	x.t.Helper()
	listed := &hubloov1.ListSessionsResponse{}
	x.call(http.MethodGet, "/v1/sessions?include_archived=true", nil, listed)
	byRole := map[hubloov1.TaskRole][]*hubloov1.Session{}
	for _, s := range listed.GetSessions() {
		byRole[s.GetTaskRole()] = append(byRole[s.GetTaskRole()], s)
	}
	return byRole
}

// at returns the session that does a sub-task, once its agent works.
func (x *executions) at(taskID string) *hubloov1.Session {
	x.t.Helper()
	x.becomes(taskID, running)
	var got hubloov1.GetSessionResponse
	require.Eventually(x.t, func() bool {
		sessionID := x.get(taskID).GetSessionId()
		if sessionID == "" {
			return false
		}
		got.Reset()
		x.call(http.MethodGet, "/v1/sessions/"+sessionID, nil, &got)
		return got.GetSession().GetState() == hubloov1.SessionState_SESSION_STATE_WORKING
	}, 3*timeout, 5*time.Millisecond)
	return got.GetSession()
}

// dirOf is the folder the agent of a session works in.
func dirOf(s *hubloov1.Session) string {
	if dir := s.GetWorksite().GetDir(); dir != "" {
		return dir
	}
	return s.GetCwd()
}

// lets has the agents that work in folders finish.
func (x *executions) lets(sessions ...*hubloov1.Session) {
	x.t.Helper()
	for _, s := range sessions {
		require.NoError(x.t, os.WriteFile(filepath.Join(dirOf(s), finishGate), nil, 0o600))
	}
}

// heard returns the messages given to a session, oldest first, each with who wrote it.
func (x *executions) heard(sessionID string) []*hubloov1.UserMessage {
	x.t.Helper()
	items := &hubloov1.ListItemsResponse{}
	x.call(http.MethodGet, "/v1/sessions/"+sessionID+"/items", nil, items)
	var messages []*hubloov1.UserMessage
	for _, it := range items.GetItems() {
		if m := it.GetUserMessage(); m != nil {
			messages = append(messages, m)
		}
	}
	return messages
}

func TestATaskWithParallelSubtasksInTwoProjectsGoesToItsEnd(t *testing.T) {
	x := newExecutions(t, true)
	top := x.create("", "Share a ride", "")
	routes, screen := x.create(top, slowWork+" routes", "api"), x.create(top, slowWork+" screen", "app")
	check := x.create(top, "Check the whole", "api", routes, screen)
	criterion := &hubloov1.AddCriterionResponse{}
	x.call(http.MethodPost, "/v1/tasks/"+routes+"/criteria", &hubloov1.AddCriterionRequest{Text: "The route answers"}, criterion)

	launched := x.launch(top, withAgents)

	// Both work at the same time, each in a site of its own.
	one, two := x.at(routes), x.at(screen)
	assert.NotEqual(t, dirOf(one), dirOf(two))
	assert.Equal(t, todo, x.get(check).GetStatus())
	x.lets(one, two)
	it := x.becomes(top, review)

	assert.Equal(t, hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_ENDED, it.GetExecution().GetState())
	for _, id := range []string{routes, screen, check} {
		assert.Equal(t, done, x.get(id).GetStatus())
	}
	proven := x.get(routes).GetCriteria()[0]
	assert.True(t, proven.GetDone())
	assert.NotEmpty(t, proven.GetProofArtefactId())
	urls := map[string]bool{}
	for _, pull := range it.GetPullRequests() {
		urls[pull.GetUrl()] = true
	}
	assert.Equal(t, map[string]bool{"https://github.com/acme/api/pull/1": true, "https://github.com/acme/app/pull/1": true}, urls)

	byRole := x.sessions()
	require.Len(t, byRole[orchestrator], 1)
	assert.Len(t, byRole[worker], 3)
	assert.Len(t, byRole[reviewer], 2, "each pull request has its reviewer")
	driver := byRole[orchestrator][0]
	assert.Equal(t, launched.GetExecution().GetSessionId(), driver.GetId())
	assert.Equal(t, "Orchestrator", driver.GetTitle())
	assert.Equal(t, slowWork+" routes", one.GetTitle())
	assert.Equal(t, "opus", one.GetSettings().GetModel())
	start := starts(t, dirOf(driver))[0]
	assert.Contains(t, start.GetSystemPromptAppend(), strings.TrimSpace(tasktext.Text(orchestrator)))
	assert.Equal(t, []string{dirOf(driver) + "-2"}, start.GetAdditionalDirectories(), "it works in the site of the other project too")
	for _, m := range x.heard(driver.GetId()) {
		assert.NotNil(t, m.GetSender(), "the user wrote none of its messages")
	}
	assert.Equal(t, "Hubloo", x.heard(one.GetId())[0].GetSender().GetName())
	x.stop()
	assert.NotContains(t, string(x.logs.Bytes()), "The route answers", "what a task says is never logged")
	assert.NotContains(t, string(x.logs.Bytes()), "follow the events of colony", "the colony of the machine is left alone")
}

func TestAnExecutionSurvivesARestartInTheMiddle(t *testing.T) {
	x := newExecutions(t, true)
	top := x.create("", "Share a ride", "api")
	first, second := x.create(top, slowWork+" routes", ""), x.create(top, slowWork+" screen", "app")
	last := x.create(top, "Check the whole", "", first, second)
	x.launch(top, withAgents)
	one, two := x.at(first), x.at(second)
	driver := x.sessions()[orchestrator][0]
	// The orchestrator has nothing to do until one of them ends.
	require.Eventually(t, func() bool {
		return x.sessions()[orchestrator][0].GetState() == hubloov1.SessionState_SESSION_STATE_WAITING
	}, timeout, 5*time.Millisecond)
	told := len(x.heard(driver.GetId()))

	x.stop()
	// The fake agents keep no conversation: one stands where Claude Code would keep each, to resume.
	kept := filepath.Join(x.cfg.ClaudeProjectsDir, "-work")
	require.NoError(t, os.MkdirAll(kept, 0o700))
	for _, s := range []*hubloov1.Session{one, two, driver} {
		require.NoError(t, os.WriteFile(filepath.Join(kept, starts(t, dirOf(s))[0].GetSessionId()+".jsonl"), nil, 0o600))
	}
	x.start()

	x.at(first)
	x.at(second)
	assert.Equal(t, running, x.get(top).GetStatus())
	assert.Len(t, x.heard(driver.GetId()), told, "the orchestrator is told nothing twice")
	x.lets(one, two)
	x.becomes(top, review)
	assert.Equal(t, done, x.get(last).GetStatus())
	byRole := x.sessions()
	assert.Len(t, byRole[orchestrator], 1)
	assert.Len(t, byRole[worker], 3, "no sub-task was started twice")
	x.stop()
}

func TestAnExecutionPausedStartsNothingUntilItIsResumed(t *testing.T) {
	x := newExecutions(t, true)
	top := x.create("", "Share a ride", "api")
	first := x.create(top, slowWork+" routes", "")
	second := x.create(top, "Screen", "", first)
	x.launch(top, withAgents)
	one := x.at(first)

	answer := &hubloov1.PauseExecutionResponse{}
	x.call(http.MethodPost, "/v1/tasks/"+top+"/execution/pause", nil, answer)
	assert.Equal(t, hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_PAUSED, answer.GetTask().GetExecution().GetState())
	x.lets(one)
	x.becomes(first, done)
	added := x.create(top, "Added meanwhile", "")
	assert.Equal(t, todo, x.get(second).GetStatus(), "what it frees waits")
	assert.Equal(t, running, x.get(top).GetStatus())

	x.call(http.MethodPost, "/v1/tasks/"+top+"/execution/resume", nil, &hubloov1.ResumeExecutionResponse{})

	x.becomes(top, review)
	assert.Equal(t, done, x.get(second).GetStatus())
	assert.Equal(t, done, x.get(added).GetStatus(), "the resume takes in what was added since")
	x.stop()
}

func TestABlockedSubtaskGoesOnOnceTheUserAnswers(t *testing.T) {
	x := newExecutions(t, true)
	top := x.create("", "Share a ride", "api")
	asks, other := x.create(top, asksFirst+" for a name", ""), x.create(top, "Screen", "")
	x.launch(top, withAgents)

	x.becomes(asks, blocked)
	x.becomes(top, blocked)
	x.becomes(other, done)
	sessionID := x.get(asks).GetSessionId()
	require.Eventually(t, func() bool {
		items := &hubloov1.ListItemsResponse{}
		x.call(http.MethodGet, "/v1/sessions/"+sessionID+"/items", nil, items)
		for _, it := range items.GetItems() {
			if it.GetAgentText().GetText() == asked {
				return true
			}
		}
		return false
	}, timeout, 5*time.Millisecond, "the question is in the chat of the sub-task")
	assert.Equal(t, blocked, x.get(top).GetStatus(), "it waits as long as the user takes")

	x.call(http.MethodPost, "/v1/sessions/"+sessionID+"/messages", &hubloov1.SendMessageRequest{ClientMessageId: "answer", Text: "/v1/share"}, nil)

	x.becomes(top, review)
	assert.Equal(t, done, x.get(asks).GetStatus())
	x.stop()
}

func TestAnExecutionWithoutColonySharesTheFolder(t *testing.T) {
	x := newExecutions(t, false)
	top := x.create("", "Tidy the notes", "notes")
	first, second := x.create(top, slowWork+" index", ""), x.create(top, slowWork+" links", "")
	x.launch(top, withAgents)

	one, two := x.at(first), x.at(second)
	x.lets(one)
	it := x.becomes(top, review)

	for _, s := range []*hubloov1.Session{one, two, x.sessions()[orchestrator][0]} {
		assert.Nil(t, s.GetWorksite(), "hubloo prepares no worktree")
		assert.Equal(t, "notes", filepath.Base(s.GetCwd()))
	}
	assert.Contains(t, x.heard(one.GetId())[0].GetText(), "Other agents work in this folder at the same time as you")
	assert.Empty(t, it.GetPullRequests(), "none is asked for")
	assert.Empty(t, x.sessions()[reviewer])
	x.stop()
}

func TestOneChatDoesATaskOnItsBranch(t *testing.T) {
	x := newExecutions(t, true)
	top := x.create("", "Share a ride", "api")
	first, second := x.create(top, "Routes", ""), x.create(top, "Screen", "")

	x.launch(top, inChat)

	it := x.becomes(top, review)
	assert.Equal(t, done, x.get(first).GetStatus())
	assert.Equal(t, done, x.get(second).GetStatus())
	assert.Len(t, it.GetPullRequests(), 1)
	byRole := x.sessions()
	assert.Len(t, byRole[orchestrator], 1)
	assert.Empty(t, byRole[worker], "one session does them all")
	assert.Len(t, byRole[reviewer], 1)
	x.stop()
}
