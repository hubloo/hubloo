package e2e_test

import (
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/executor/claudecode"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/tasktext"
)

func TestTheTasksReachTheStreamAndOutliveARestart(t *testing.T) {
	h := newHarness(t)
	h.start()
	s, _ := h.dial()
	s.subscribe(0)
	space := &hubloov1.CreateSpaceResponse{}
	h.call(http.MethodPost, "/v1/spaces", &hubloov1.CreateSpaceRequest{Name: "Home"}, space)
	made := &hubloov1.CreateTaskResponse{}
	h.call(http.MethodPost, "/v1/tasks", &hubloov1.CreateTaskRequest{SpaceId: space.GetSpace().GetId(), Title: "Task"}, made)
	taskID := made.GetTask().GetId()

	s.until(func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetTaskChanged().GetTaskId() == taskID })
	req, err := http.NewRequestWithContext(t.Context(), http.MethodPost,
		"http://hubloo/v1/tasks/"+taskID+"/artefacts/file?name=notes.md", strings.NewReader("# Notes"))
	require.NoError(t, err)
	resp, err := h.client().Do(req)
	require.NoError(t, err)
	defer func() { _ = resp.Body.Close() }()
	body, err := io.ReadAll(resp.Body)
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, resp.StatusCode, string(body))
	var added hubloov1.Artefact
	require.NoError(t, protojson.Unmarshal(body, &added))

	h.stop()
	h.start()

	page := &hubloov1.GetTaskResponse{}
	h.call(http.MethodGet, "/v1/tasks/"+taskID, nil, page)
	assert.Equal(t, "Task", page.GetTask().GetTitle())
	require.Len(t, page.GetArtefacts(), 1)
	assert.Equal(t, added.GetPath(), page.GetArtefacts()[0].GetPath())
	content, err := os.ReadFile(page.GetArtefacts()[0].GetPath())
	require.NoError(t, err)
	assert.Equal(t, "# Notes", string(content))
	h.call(http.MethodDelete, "/v1/spaces/"+space.GetSpace().GetId(), nil, &hubloov1.DeleteSpaceResponse{})
	assert.NoFileExists(t, added.GetPath())
}

// chatting is a session whose agent the test has call the tools of hubloo.
type chatting struct {
	h    *harness
	live *stream
	id   string
	cwd  string
	sent int
}

// openChat creates a session of a task, or an ordinary one without taskID, whose agent first calls a
// tool, and returns it with what the tool returned.
func openChat(t *testing.T, h *harness, live *stream, taskID, tool, input string) (*chatting, string) {
	t.Helper()
	c := &chatting{h: h, live: live, cwd: t.TempDir()}
	var created hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", &hubloov1.CreateSessionRequest{
		Cwd: c.cwd, TaskId: taskID, ClientMessageId: "first-" + taskID, Text: callText + tool + " " + input,
	}, &created)
	c.id = created.GetSession().GetId()
	assert.Equal(t, taskID, created.GetSession().GetTaskId())
	return c, c.returned()
}

// call has the agent call a tool, and returns what it returned.
func (c *chatting) call(tool, input string) string {
	c.h.t.Helper()
	c.sent++
	c.h.call(http.MethodPost, "/v1/sessions/"+c.id+"/messages", &hubloov1.SendMessageRequest{
		ClientMessageId: c.id + "-" + strconv.Itoa(c.sent), Text: callText + tool + " " + input,
	}, nil)
	return c.returned()
}

// returned waits for the end of a turn and returns what its tool returned. The call itself never
// shows.
func (c *chatting) returned() string {
	c.h.t.Helper()
	said := ""
	for _, frame := range untilTurnEnds(c.live) {
		it := frame.GetEvent().GetItem()
		assert.Nil(c.h.t, it.GetToolCall(), "the tools of hubloo stay out of the conversation")
		if output, ok := strings.CutPrefix(it.GetAgentText().GetText(), chosenSaid); ok {
			said = output
		}
	}
	return said
}

// newTask creates a task in a space of its own.
func newTask(h *harness) string {
	h.t.Helper()
	space := &hubloov1.CreateSpaceResponse{}
	h.call(http.MethodPost, "/v1/spaces", &hubloov1.CreateSpaceRequest{Name: "Home"}, space)
	made := &hubloov1.CreateTaskResponse{}
	h.call(http.MethodPost, "/v1/tasks", &hubloov1.CreateTaskRequest{SpaceId: space.GetSpace().GetId(), Title: "Share a ride"}, made)
	return made.GetTask().GetId()
}

func toolsOf(start *runnerv1.Start) []string {
	names := make([]string, len(start.GetTools()))
	for i, d := range start.GetTools() {
		names[i] = d.GetName()
	}
	return names
}

func TestAChatOfATaskWritesItsIntentionAndCutsIt(t *testing.T) {
	h := newHarness(t)
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	taskID := newTask(h)
	page := func() *hubloov1.Task {
		got := &hubloov1.GetTaskResponse{}
		h.call(http.MethodGet, "/v1/tasks/"+taskID, nil, got)
		return got.GetTask()
	}

	// The agent starts with the text and the tools of the chats, and reads its task.
	c, read := openChat(t, h, live, taskID, "read_task", `{}`)
	assert.Contains(t, read, "# Share a ride\n\n- Task: "+taskID+", revision 1\n")
	assert.Equal(t, c.id, page().GetSessionId())
	first := starts(t, c.cwd)[0]
	assert.Contains(t, first.GetSystemPromptAppend(), strings.TrimSpace(tasktext.Text(hubloov1.TaskRole_TASK_ROLE_CHAT)))
	assert.Subset(t, toolsOf(first), []string{"read_task", "write_brief", "add_subtasks", "set_title"})

	// It writes the intention, with the criteria, then cuts the task.
	assert.Contains(t, c.call("write_brief",
		`{"revision":1,"document":"# Why\n\nTo ride together.","wants":["See each other live"],"not_wants":["An account"],"criteria":[{"text":"Both phones show both riders"}]}`),
		"The brief is written.")
	assert.Contains(t, c.call("write_brief", `{"revision":1,"document":"# Mine","wants":[]}`), "Refused: ", "over a text it did not read")
	assert.Contains(t, c.call("add_subtasks", `{"subtasks":[
		{"key":"api","title":"Routes","document":"# Routes","criteria":["They answer"],"folder":"`+c.cwd+`"},
		{"title":"Map","waits_for":["api"]}]}`), "The sub-tasks are added:")

	it := page()
	assert.True(t, it.GetHasIntention())
	assert.Equal(t, []string{"See each other live"}, it.GetWants())
	assert.Equal(t, []string{"An account"}, it.GetNotWants())
	require.Len(t, it.GetCriteria(), 1)
	document := &hubloov1.GetIntentionResponse{}
	h.call(http.MethodGet, "/v1/tasks/"+taskID+"/intention", nil, document)
	assert.Equal(t, "# Why\n\nTo ride together.", document.GetDocument())
	listed := &hubloov1.ListTasksResponse{}
	h.call(http.MethodGet, "/v1/spaces/"+it.GetSpaceId()+"/tasks", nil, listed)
	require.Len(t, listed.GetTasks(), 3)
	byTitle := map[string]*hubloov1.Task{}
	for _, one := range listed.GetTasks() {
		byTitle[one.GetTitle()] = one
	}
	require.Len(t, byTitle["Routes"].GetFolders(), 1)
	assert.Equal(t, taskID, byTitle["Map"].GetParentId())
	assert.Equal(t, []string{byTitle["Routes"].GetId()}, byTitle["Map"].GetWaitsForIds())

	// It proves the criterion with a file of its own.
	require.NoError(t, os.WriteFile(filepath.Join(c.cwd, "riders.txt"), []byte("two"), 0o600))
	added := c.call("add_artefact", `{"path":"`+filepath.Join(c.cwd, "riders.txt")+`"}`)
	artefactID := strings.Fields(strings.TrimPrefix(added, "The artefact "))[0]
	assert.Contains(t, c.call("prove_criterion", `{"criterion_id":"`+it.GetCriteria()[0].GetId()+`","artefact_id":"`+artefactID+`"}`), "1 of 1 criteria")
	assert.Equal(t, artefactID, page().GetCriteria()[0].GetProofArtefactId())

	// A message of the user puts a blocked task back to running.
	h.call(http.MethodPatch, "/v1/tasks/"+taskID, &hubloov1.UpdateTaskRequest{Status: hubloov1.TaskStatus_TASK_STATUS_BLOCKED.Enum()}, &hubloov1.UpdateTaskResponse{})
	assert.Contains(t, c.call("read_task", `{}`), "- Status: running")

	// The chat outlives its task, its agent stopped, and the next one knows nothing of it. The fake agent
	// keeps no conversation: one stands where Claude Code would keep it, for the next to resume.
	kept := filepath.Join(h.cfg.ClaudeProjectsDir, "-work")
	require.NoError(t, os.MkdirAll(kept, 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(kept, first.GetSessionId()+".jsonl"), nil, 0o600))
	h.call(http.MethodDelete, "/v1/tasks/"+taskID, nil, &hubloov1.DeleteTaskResponse{})
	live.until(isSession(func(s *hubloov1.Session) bool { return s.GetId() == c.id && s.GetTaskId() == "" }))
	require.Eventually(t, func() bool { return strings.Contains(string(h.logs.Bytes()), "agent ended") }, timeout, time.Millisecond)
	assert.Equal(t, "UNKNOWN_TOOL: read_task", c.call("read_task", `{}`))
	ran := starts(t, c.cwd)
	require.Len(t, ran, 2)
	assert.NotContains(t, toolsOf(ran[1]), "read_task")
	assert.NotContains(t, ran[1].GetSystemPromptAppend(), "This session is a chat of a task")
	h.stop()
}

// briefLanguage is the language of the app whose user opens the brief of a task.
const briefLanguage = "fr"

func TestTheBriefOfATaskStartsWithoutAWordOfTheUser(t *testing.T) {
	h := newHarness(t)
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	taskID := newTask(h)
	c := &chatting{h: h, live: live, cwd: t.TempDir()}
	press := func() *hubloov1.Session {
		created := &hubloov1.CreateSessionResponse{}
		h.call(http.MethodPost, "/v1/sessions", &hubloov1.CreateSessionRequest{
			Cwd: c.cwd, TaskId: taskID, ClientMessageId: "brief-1",
			TaskStart: hubloov1.TaskStart_TASK_START_INTENTION, Language: briefLanguage,
		}, created)
		return created.GetSession()
	}

	opened := press()
	c.id = opened.GetId()
	assert.Equal(t, hubloov1.TaskStart_TASK_START_INTENTION, opened.GetTaskStart())
	assert.Equal(t, c.id, press().GetId(), "two presses make one session")
	assert.Contains(t, c.returned(), "# Share a ride\n\n- Task: "+taskID, "the agent reads the task on its own")

	// Its item shows what started it and the search finds it, as in an execution, but it names nothing.
	kept := func() (*hubloov1.UserMessage, *hubloov1.Session) {
		items := &hubloov1.ListItemsResponse{}
		h.call(http.MethodGet, "/v1/sessions/"+c.id+"/items", nil, items)
		read := &hubloov1.GetSessionResponse{}
		h.call(http.MethodGet, "/v1/sessions/"+c.id, nil, read)
		require.NotEmpty(t, items.GetItems())
		return items.GetItems()[0].GetUserMessage(), read.GetSession()
	}
	first, sess := kept()
	start := tasktext.Start(hubloov1.TaskStart_TASK_START_INTENTION, tasktext.Name("Share a ride", taskID), briefLanguage)
	assert.True(t, proto.Equal(&hubloov1.UserMessage{
		ClientMessageId: "brief-1", Text: start, Sender: &hubloov1.MessageSender{Name: "Hubloo"},
	}, first), first)
	assert.Empty(t, sess.GetTitle())
	found := func(query string) int {
		hits := &hubloov1.SearchResponse{}
		h.call(http.MethodGet, "/v1/search?query="+query, nil, hits)
		return len(hits.GetHits())
	}
	assert.Positive(t, found("nothing+more+yet"))
	assert.Positive(t, found("revision"), "what the agent says is found")

	// The user goes on as in any chat, whose first message names it.
	assert.Contains(t, c.call("read_task", `{"task_id":"`+taskID+`"}`), "# Share a ride")
	_, sess = kept()
	assert.True(t, strings.HasPrefix(sess.GetTitle(), callText+"read_task"), sess.GetTitle())
	h.stop()
	h.start()
	first, sess = kept()
	assert.Equal(t, "Hubloo", first.GetSender().GetName())
	assert.Equal(t, hubloov1.TaskStart_TASK_START_INTENTION, sess.GetTaskStart())
	h.stop()
}

func TestAnOrdinarySessionHasNoneOfTheToolsOfTheTasks(t *testing.T) {
	h := newHarness(t)
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	newTask(h)

	c, read := openChat(t, h, live, "", "read_task", `{}`)

	assert.Equal(t, "UNKNOWN_TOOL: read_task", read)
	for _, tool := range []string{
		"update_task", "write_brief", "add_subtasks", "add_folders", "add_artefact", "prove_criterion", "record_pull_request",
	} {
		assert.Equal(t, "UNKNOWN_TOOL: "+tool, c.call(tool, `{}`))
	}
	ran := starts(t, c.cwd)
	require.Len(t, ran, 1)
	assert.Equal(t, claudecode.SystemPrompt(), ran[0].GetSystemPromptAppend())
	for _, name := range toolsOf(ran[0]) {
		assert.NotContains(t, name, "task")
		assert.NotContains(t, []string{"write_brief", "add_artefact", "prove_criterion", "record_pull_request"}, name)
	}
	h.stop()
}
