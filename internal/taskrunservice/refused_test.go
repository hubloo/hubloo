package taskrunservice_test

import (
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskrun/runtools"
)

// refuse makes the database refuse every write of a kind on a table, until the function it returns.
func (h *harness) refuse(kind, table string) (allow func()) {
	h.t.Helper()
	name := "refuse_" + strings.ToLower(kind) + "_" + table
	_, err := h.db.ExecContext(h.t.Context(), "CREATE TRIGGER "+name+" BEFORE "+kind+" ON "+table+" BEGIN SELECT RAISE(ABORT, 'refused'); END")
	require.NoError(h.t, err)
	return func() {
		_, err := h.db.ExecContext(h.t.Context(), "DROP TRIGGER "+name)
		require.NoError(h.t, err)
	}
}

// writes are the kinds of writes an execution may make, each on its table.
var writes = [][2]string{
	{"UPDATE", "task_executions"}, {"INSERT", "events"}, {"UPDATE", "tasks"}, {"INSERT", "task_messages"},
}

func TestAChangeTheDatabaseRefusesChangesNothing(t *testing.T) {
	for _, write := range writes {
		t.Run(write[0]+" "+write[1], func(t *testing.T) {
			h := setUp(t)
			top := h.create("", "Task", "/work/api")
			first, second := h.create(top, "First", ""), h.create(top, "Second", "")
			driver := h.launch(top, agents)
			one := h.does(driver, first)[0]
			before := h.executions(top)[0]
			h.stop()
			allow := h.refuse(write[0], write[1])
			for name, change := range map[string]func() error{
				"block":        func() error { _, err := h.agents.Block(t.Context(), h.owner, one, question); return err },
				"block all":    func() error { _, err := h.agents.Block(t.Context(), h.owner, driver, question); return err },
				"finish":       func() error { _, err := h.agents.Finish(t.Context(), h.owner, one); return err },
				"take out":     func() error { return h.update(first, blocked) },
				"take out all": func() error { return h.update(top, todo) },
				"start": func() error {
					_, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: second}})
					return err
				},
			} {
				if write[1] == "task_messages" && (name == "start" || name == "block all") || write[1] == "tasks" && name == "finish" {
					// The orchestrator reads what follows in the answer, and a sub-task finished runs until it is
					// gathered.
					continue
				}
				require.ErrorContains(t, change(), "refused", name)
			}
			allow()
			after := h.executions(top)[0]
			assert.Equal(t, before.Parts, after.Parts)
			assert.Equal(t, before.State, after.State)
			h.start()
		})
	}
}

// update gives a task a status by hand.
func (h *harness) update(taskID string, status hubloov1.TaskStatus) error {
	_, err := h.runs.UpdateTask(h.t.Context(), h.owner, &hubloov1.UpdateTaskRequest{TaskId: taskID, Status: &status})
	return err
}

func TestALaunchTheDatabaseRefusesLeavesNoExecution(t *testing.T) {
	for _, write := range append([][2]string{{"INSERT", "commands"}, {"INSERT", "task_executions"}}, writes[:3]...) {
		t.Run(write[0]+" "+write[1], func(t *testing.T) {
			h := setUp(t)
			top := h.create("", "Task", "/work/api")
			h.create(top, "First", "")
			start := func() error {
				_, err := h.runs.Start(t.Context(), h.owner, &hubloov1.StartExecutionRequest{TaskId: top, Mode: agents, CommandId: "cmd"})
				return err
			}
			allow := h.refuse(write[0], write[1])
			require.ErrorContains(t, start(), "refused")
			allow()
			assert.Empty(t, h.executions(top))
			assert.Equal(t, todo, h.get(top).GetStatus())
			require.NoError(t, start())
		})
	}
}

func TestTheCommandsOfTheUserTheDatabaseRefuses(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	h.does(driver, first)
	h.create(top, "Added", "")
	h.stop()
	allow := h.refuse("UPDATE", "task_executions")
	_, err := h.runs.Pause(t.Context(), h.owner, top)
	require.ErrorContains(t, err, "refused")
	_, err = h.runs.ResumeExecution(t.Context(), h.owner, top)
	require.ErrorContains(t, err, "refused")
	allow()
	allow = h.refuse("INSERT", "task_messages")
	_, err = h.runs.ResumeExecution(t.Context(), h.owner, top)
	require.ErrorContains(t, err, "refused")
	allow()
}

func TestTheReviewsTheDatabaseRefuses(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	h.does(driver, first)
	url := h.records(top, "acme/api", 1)
	h.stop()
	for _, write := range writes[:2] {
		allow := h.refuse(write[0], write[1])
		_, err := h.agents.StartReview(t.Context(), h.owner, driver, url)
		require.ErrorContains(t, err, "refused")
		_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, first, true)
		require.Error(t, err)
		allow()
	}
	h.start()
	_, err := h.agents.StartReview(t.Context(), h.owner, driver, url)
	require.NoError(t, err)
	var reader string
	require.Eventually(t, func() bool {
		reader = h.executions(top)[0].Review(url).SessionID
		return reader != ""
	}, waitFor, time.Millisecond)
	h.hears(reader, "Review the pull request")
	h.stop()
	allow := h.refuse("UPDATE", "task_executions")
	_, err = h.agents.FinishReview(t.Context(), h.owner, reader, "")
	require.ErrorContains(t, err, "refused")
	allow()
}

func TestAReviewerWhoseChatIsDeletedIsReplaced(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	h.create(top, "First", "")
	driver := h.launch(top, agents)
	url := h.records(top, "acme/api", 1)
	reader := func(not string) (sessionID string) {
		require.Eventually(t, func() bool {
			sessionID = h.executions(top)[0].Review(url).SessionID
			return sessionID != "" && sessionID != not
		}, waitFor, time.Millisecond)
		h.hears(sessionID, "Review the pull request")
		return sessionID
	}
	_, err := h.agents.StartReview(t.Context(), h.owner, driver, url)
	require.NoError(t, err)
	gone := reader("")
	_, err = h.repo.Delete(t.Context(), h.owner, gone)
	require.NoError(t, err)
	h.sessions.mu.Lock()
	h.sessions.byCommand = map[string]string{}
	h.sessions.mu.Unlock()
	h.tasksChanged(top)
	require.Eventually(t, func() bool { return h.executions(top)[0].Review(url).State == taskrun.ReviewNone }, waitFor, time.Millisecond)

	_, err = h.agents.StartReview(t.Context(), h.owner, driver, url)

	require.NoError(t, err)
	assert.NotEqual(t, gone, reader(gone))
}

func TestASessionFailingToOpenIsTriedAgain(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	url := h.records(top, "acme/api", 1)
	h.sessions.mu.Lock()
	h.sessions.openErr = errBoom
	h.sessions.mu.Unlock()
	_, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: first}})
	require.NoError(t, err)
	_, err = h.agents.StartReview(t.Context(), h.owner, driver, url)
	require.NoError(t, err)
	assert.Equal(t, running, h.get(top).GetStatus())
	h.sessions.mu.Lock()
	h.sessions.openErr = nil
	h.sessions.mu.Unlock()

	require.Eventually(t, func() bool {
		h.tasksChanged(top)
		e := h.executions(top)[0]
		return e.Part(first).SessionID != "" && e.Review(url).SessionID != ""
	}, waitFor, time.Millisecond)
}

func TestTheMergeOfAPullRequestIsReadFromTheSiteOfItsSession(t *testing.T) {
	h := setUp(t)
	h.colony.mu.Lock()
	h.colony.served = ""
	h.colony.mu.Unlock()
	top := h.create("", "Task", "")
	first, second := h.create(top, "First", "/work/api"), h.create(top, "Second", "/work/app")
	driver := h.launch(top, agents)
	sessions := h.does(driver, first, second)
	api, app := h.records(top, "acme/api", 1), h.records(top, "acme/app", 1)
	h.tasksChanged(top)
	require.Eventually(t, func() bool { return len(h.executions(top)[0].Reviews) == 2 }, waitFor, time.Millisecond)

	// Without a site, the folder of the session tells its repository.
	h.insp.mu.Lock()
	h.insp.pulls[sessions[1]] = &hubloov1.PullRequest{Number: 1, State: hubloov1.PullRequestState_PULL_REQUEST_STATE_MERGED}
	h.insp.mu.Unlock()
	h.insp.merged(h.owner, sessions[1])
	assert.False(t, h.executions(top)[0].Review(api).Merged)
	assert.True(t, h.executions(top)[0].Review(app).Merged)

	// In a folder no project is known by, the number alone does.
	s, err := h.repo.Get(t.Context(), h.owner, sessions[0])
	require.NoError(t, err)
	s = proto.CloneOf(s)
	s.Cwd = "/work/elsewhere"
	require.NoError(t, h.repo.Update(t.Context(), h.owner, s))
	h.insp.mu.Lock()
	h.insp.pulls[sessions[0]] = &hubloov1.PullRequest{Number: 1, State: hubloov1.PullRequestState_PULL_REQUEST_STATE_MERGED}
	h.insp.mu.Unlock()
	h.insp.merged(h.owner, sessions[0])
	assert.True(t, h.executions(top)[0].Review(api).Merged)
}

func TestTheNextLaunchKnowsThePullRequestsOfTheOneBefore(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	one := h.does(driver, first)[0]
	url := h.records(top, "acme/api", 1)
	_, err := h.agents.Finish(t.Context(), h.owner, one)
	require.NoError(t, err)
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, first, false)
	require.NoError(t, err)
	_, err = h.agents.StartReview(t.Context(), h.owner, driver, url)
	require.NoError(t, err)
	var reader string
	require.Eventually(t, func() bool {
		reader = h.executions(top)[0].Review(url).SessionID
		return reader != ""
	}, waitFor, time.Millisecond)
	h.hears(reader, "Review")
	_, err = h.agents.FinishReview(t.Context(), h.owner, reader, "")
	require.NoError(t, err)
	require.Equal(t, review, h.get(top).GetStatus())

	h.create(top, "Second", "")
	assert.Equal(t, todo, h.get(top).GetStatus(), "a new sub-task reopens the task")
	again := h.launch(top, agents)

	h.hears(again, "Pull requests an earlier execution opened: "+url+". Go on with each while it is open.", "on colony/"+driver)
	assert.Equal(t, taskrun.ReviewApproved, h.executions(top)[0].Review(url).State)

	// Once it is merged, the next one starts from a branch of its own.
	h.set(top, todo)
	h.insp.merged(h.owner, driver)
	h.insp.merged(h.owner, again)
	third := h.launch(top, agents)
	opened := h.hears(third, "The user launched the execution")
	assert.Contains(t, opened.text, "on colony/"+third)
	assert.NotContains(t, opened.text, "an earlier execution opened")
}
