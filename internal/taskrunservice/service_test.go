package taskrunservice_test

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskrun/runtools"
	"github.com/hubloo/hubloo/internal/taskservice"
)

func TestAnExecutionGoesToItsEndWithAReviewedPullRequestPerProject(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride", "")
	routes, screen := h.create(top, "Routes", "/work/api"), h.create(top, "Screen", "/work/app")
	check := h.create(top, "Check", "/work/api", routes, screen)

	driver := h.launch(top, agents)

	first := h.hears(driver, "“Share a ride” ("+top+")")
	assert.Equal(t, "Hubloo", first.from)
	assert.Contains(t, first.text, "- github.com/acme/api: /envs/"+driver+", on colony/"+driver+", the branch of the task.")
	assert.Contains(t, first.text, "- github.com/acme/app: /envs/"+driver+"-2, on colony/"+driver+"-2, the branch of the task.")
	assert.Contains(t, first.text, "Ready to start: “Routes” ("+routes+"), “Screen” ("+screen+").")
	assert.NotContains(t, first.text, "Check", "one that waits is not said ready")
	opened := h.sessions.opened[0]
	assert.Equal(t, "Orchestrator", opened.Title)
	assert.Equal(t, orchestrator, opened.Role)
	assert.Equal(t, "/work/api", opened.Cwd)

	// Both start at once, each on a branch of its own.
	started, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: routes, Note: "Mind the names."}, {TaskID: screen}})
	require.NoError(t, err)
	assert.Contains(t, started, "Started: “Routes” ("+routes+"), “Screen” ("+screen+").")
	require.Eventually(t, func() bool { return h.get(routes).GetSessionId() != "" && h.get(screen).GetSessionId() != "" }, waitFor, 1e6)
	one, two := h.get(routes).GetSessionId(), h.get(screen).GetSessionId()
	order := h.hears(one, "Do the sub-task “Routes”")
	assert.Contains(t, order.text, "started from colony/"+driver+", the branch of the task")
	assert.Contains(t, order.text, "The orchestrator adds: Mind the names.")
	h.hears(two, "Do the sub-task “Screen”", "started from colony/"+driver+"-2")
	sess, err := h.repo.Get(t.Context(), h.owner, one)
	require.NoError(t, err)
	assert.Equal(t, worker, sess.GetTaskRole())
	assert.Equal(t, "opus", sess.GetSettings().GetModel(), "it runs with the settings of the orchestrator")
	assert.Equal(t, "colony/"+one, sess.GetWorksite().GetBranch())
	assert.Equal(t, running, h.get(routes).GetStatus())
	assert.Equal(t, running, h.get(top).GetStatus())

	// The orchestrator is told of each end, gathers it, and has the pull request to open first.
	_, err = h.agents.Finish(t.Context(), h.owner, one)
	require.NoError(t, err)
	h.hears(driver, "“Routes” ("+routes+") is finished on the branch colony/"+one+" of acme/api: check its proofs")
	assert.Equal(t, running, h.get(routes).GetStatus(), "its work is still to be gathered")
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, routes, false)
	refuses(t, err, "no open pull request in acme/api yet: push colony/"+driver)
	api := h.records(top, "acme/api", 7)
	merged, err := h.agents.MarkMerged(t.Context(), h.owner, driver, routes, false)
	require.NoError(t, err)
	assert.Contains(t, merged, "“Routes” ("+routes+") is done.")
	assert.NotContains(t, merged, "start_review", "another sub-task of the project is left")
	assert.Equal(t, done, h.get(routes).GetStatus())
	_, err = h.agents.Finish(t.Context(), h.owner, two)
	require.NoError(t, err)
	app := h.records(top, "acme/app", 3)
	merged, err = h.agents.MarkMerged(t.Context(), h.owner, driver, screen, false)
	require.NoError(t, err)
	assert.Contains(t, merged, "Nothing is left to gather for "+app+": mark it ready with gh, then call start_review.")
	assert.Contains(t, merged, "Ready to start: “Check” ("+check+").", "what it frees is told with the answer")
	assert.Zero(t, h.heard(driver, "“Check”"), "and never twice")

	// The last one changes nothing: there is nothing to merge.
	last := h.does(driver, check)[0]
	_, err = h.agents.Finish(t.Context(), h.owner, last)
	require.NoError(t, err)
	merged, err = h.agents.MarkMerged(t.Context(), h.owner, driver, check, true)
	require.NoError(t, err)
	assert.Contains(t, merged, api)
	assert.Equal(t, running, h.get(top).GetStatus(), "the pull requests are not reviewed")

	// A reviewer per pull request, in the site of its project.
	_, err = h.agents.StartReview(t.Context(), h.owner, driver, "https://github.com/acme/other/pull/1")
	refuses(t, err, "is not a pull request of")
	for _, url := range []string{api, app} {
		_, err = h.agents.StartReview(t.Context(), h.owner, driver, url)
		require.NoError(t, err)
		_, err = h.agents.StartReview(t.Context(), h.owner, driver, url)
		refuses(t, err, "under way")
	}
	readers := map[string]string{}
	require.Eventually(t, func() bool {
		for _, r := range h.executions(top)[0].Reviews {
			readers[r.URL] = r.SessionID
		}
		return readers[api] != "" && readers[app] != ""
	}, waitFor, 1e6)
	h.hears(readers[app], "Review the pull request "+app+", made for “Share a ride”")
	sess, err = h.repo.Get(t.Context(), h.owner, readers[app])
	require.NoError(t, err)
	assert.Equal(t, reviewer, sess.GetTaskRole())
	assert.Equal(t, "Reviewer", sess.GetTitle())
	assert.Equal(t, "colony/"+driver+"-2", sess.GetWorksite().GetBranch(), "it reads the branch of the pull request")

	// One asks for changes: its worker makes them, and it reads again.
	_, err = h.agents.FinishReview(t.Context(), h.owner, readers[api], "main.go:3 leaks")
	require.NoError(t, err)
	asks := h.hears(driver, "The reviewer of "+api+" asks for changes", "main.go:3 leaks")
	assert.Equal(t, "Share a ride", asks.from)
	_, err = h.agents.Message(t.Context(), h.owner, driver, routes, "Close the file in main.go:3.")
	require.NoError(t, err)
	assert.Equal(t, "Orchestrator", h.hears(one, "The orchestrator writes to you:\n\nClose the file").from)
	_, err = h.agents.Finish(t.Context(), h.owner, one)
	require.NoError(t, err)
	assert.Equal(t, running, h.get(routes).GetStatus(), "there is more to gather")
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, routes, false)
	require.NoError(t, err)
	_, err = h.agents.StartReview(t.Context(), h.owner, driver, api)
	require.NoError(t, err)
	h.hears(readers[api], api+" changed since your review. Read it again")
	_, err = h.agents.FinishReview(t.Context(), h.owner, readers[api], "")
	require.NoError(t, err)
	assert.Equal(t, running, h.get(top).GetStatus())
	_, err = h.agents.FinishReview(t.Context(), h.owner, readers[app], "")
	require.NoError(t, err)

	h.hears(driver, "The reviewer of "+app+" approves it.", "The execution is over")
	assert.Equal(t, review, h.get(top).GetStatus())
	assert.Equal(t, ended, h.get(top).GetExecution().GetState())
	_, err = h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: routes}})
	refuses(t, err, "The execution is over")
}

func TestAnExecutionThatCannotStartIsRefused(t *testing.T) {
	h := setUp(t)
	start := func(taskID string, mode hubloov1.TaskExecutionMode) error {
		_, err := h.runs.Start(t.Context(), h.owner, &hubloov1.StartExecutionRequest{TaskId: taskID, Mode: mode, CommandId: "cmd-" + taskID})
		return err
	}
	empty := h.create("", "Empty", "/work/api")
	require.ErrorIs(t, start(empty, agents), taskrun.ErrNothingToExecute)
	require.ErrorIs(t, start(empty, 0), taskservice.ErrInvalidArgument)
	require.ErrorIs(t, start("tsk_gone", agents), task.ErrNotFound)

	deep := h.create("", "Deep", "/work/api")
	h.create(h.create(deep, "Middle", ""), "Leaf", "")
	require.ErrorIs(t, start(deep, agents), taskrun.ErrNothingToExecute)

	nowhere := h.create("", "Nowhere", "")
	h.create(nowhere, "Sub-task", "")
	require.ErrorIs(t, start(nowhere, agents), taskrun.ErrNoFolder)

	waits := h.create("", "Waits", "/work/api")
	other := h.create(waits, "Other", "")
	h.create(waits, "Sub-task", "", other)
	h.set(other, review)
	require.NoError(t, start(waits, agents), "one done by hand may end")
	require.NoError(t, start(waits, agents), "the same command again")
	_, err := h.runs.Start(t.Context(), h.owner, &hubloov1.StartExecutionRequest{TaskId: waits, Mode: agents})
	require.ErrorIs(t, err, taskrun.ErrRunning)
	assert.Len(t, h.executions(waits), 1)

	// A session that cannot be opened leaves the task as it was, and the same command starts it then.
	top := h.create("", "Task", "/work/api")
	h.create(top, "Sub-task", "")
	h.sessions.mu.Lock()
	h.sessions.openErr = errBoom
	h.sessions.mu.Unlock()
	require.ErrorIs(t, start(top, agents), errBoom)
	assert.Equal(t, todo, h.get(top).GetStatus())
	assert.Nil(t, h.get(top).GetExecution())
	h.sessions.mu.Lock()
	h.sessions.openErr = nil
	h.sessions.mu.Unlock()
	require.NoError(t, start(top, agents))
	assert.Equal(t, running, h.get(top).GetStatus())
}

func TestAPausedExecutionStartsNothingNew(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	second := h.create(top, "Second", "", first)
	driver := h.launch(top, agents)
	one := h.does(driver, first)[0]

	it, err := h.runs.Pause(t.Context(), h.owner, top)
	require.NoError(t, err)
	assert.Equal(t, paused, it.GetExecution().GetState())
	added := h.create(top, "Added", "")

	// What runs goes to its end.
	_, err = h.agents.Finish(t.Context(), h.owner, one)
	require.NoError(t, err)
	h.hears(driver, "“First”", "is finished")
	h.records(top, "acme/api", 1)
	merged, err := h.agents.MarkMerged(t.Context(), h.owner, driver, first, false)
	require.NoError(t, err)
	assert.NotContains(t, merged, "Ready to start")
	_, err = h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: second}})
	refuses(t, err, "The user paused the execution")
	h.says(driver, waiting)
	assert.Equal(t, running, h.get(top).GetStatus())

	// The resume takes in what was added since.
	it, err = h.runs.ResumeExecution(t.Context(), h.owner, top)
	require.NoError(t, err)
	assert.Equal(t, goes, it.GetExecution().GetState())
	h.hears(driver, "The user resumed the execution.", "“Second” ("+second+")", "“Added” ("+added+")")
	h.does(driver, second, added)

	for _, command := range []func(context.Context, string, string) (*hubloov1.Task, error){h.runs.Pause, h.runs.ResumeExecution} {
		_, err = command(t.Context(), h.owner, second)
		require.ErrorIs(t, err, taskrun.ErrNotRunning)
		_, err = command(t.Context(), h.owner, "tsk_gone")
		require.ErrorIs(t, err, task.ErrNotFound)
	}
}

func TestAReviewAskedForDuringAPauseStartsAtTheResume(t *testing.T) {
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
	// asks has a review asked for during a pause, which begins nothing before the resume.
	asks := func() {
		t.Helper()
		_, err := h.runs.Pause(t.Context(), h.owner, top)
		require.NoError(t, err)
		h.sessions.mu.Lock()
		opened, told := len(h.sessions.opened), len(h.sessions.told)
		h.sessions.mu.Unlock()
		said, err := h.agents.StartReview(t.Context(), h.owner, driver, url)
		require.NoError(t, err)
		assert.Contains(t, said, "once they resume it")
		time.Sleep(20 * time.Millisecond)
		h.sessions.mu.Lock()
		assert.Len(t, h.sessions.opened, opened, "no agent starts")
		assert.Len(t, h.sessions.told, told, "nor is one woken")
		h.sessions.mu.Unlock()
		assert.Equal(t, running, h.get(top).GetStatus())
		_, err = h.runs.ResumeExecution(t.Context(), h.owner, top)
		require.NoError(t, err)
	}

	asks()

	var reader string
	require.Eventually(t, func() bool {
		reader = h.executions(top)[0].Review(url).SessionID
		return reader != ""
	}, waitFor, time.Millisecond)
	h.hears(reader, "Review the pull request "+url)
	_, err = h.agents.FinishReview(t.Context(), h.owner, reader, "main.go:3 leaks")
	require.NoError(t, err)
	h.hears(driver, "asks for changes")

	asks()

	h.hears(reader, url+" changed since your review")
	_, err = h.agents.FinishReview(t.Context(), h.owner, reader, "")
	require.NoError(t, err)
	assert.Equal(t, review, h.get(top).GetStatus())
}

func TestASubtaskAddedDuringAnExecutionWaitsForTheNext(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	h.criterion(top, "The whole works")
	driver := h.launch(top, agents)
	one := h.does(driver, first)[0]
	added := h.create(top, "Added", "")
	_, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: added}})
	refuses(t, err, "“Added” ("+added+") starts once the user resumes or launches the execution")
	_, err = h.agents.Finish(t.Context(), h.owner, one)
	require.NoError(t, err)

	merged, err := h.agents.MarkMerged(t.Context(), h.owner, driver, first, true)

	require.NoError(t, err)
	assert.Contains(t, merged, "The execution is over")
	assert.Equal(t, todo, h.get(top).GetStatus(), "the user launches it again")
	assert.Equal(t, ended, h.get(top).GetExecution().GetState())
	again := h.launch(top, agents)
	assert.NotEqual(t, driver, again)
	h.hears(again, "Ready to start: “Added” ("+added+").")
	sess, err := h.repo.Get(t.Context(), h.owner, again)
	require.NoError(t, err)
	assert.Equal(t, "colony/"+driver, sess.GetWorksite().GetBranch(), "it takes up the branch of the task")
}

func TestABlockedSubtaskWaitsForItsAnswer(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first, second := h.create(top, "First", ""), h.create(top, "Second", "")
	driver := h.launch(top, agents)
	sessions := h.does(driver, first, second)

	said, err := h.agents.Block(t.Context(), h.owner, sessions[0], question)
	require.NoError(t, err)
	assert.Contains(t, said, "Ask your question as the last message")
	h.says(sessions[0], waiting)

	h.hears(driver, "“First” ("+first+") is blocked: its agent waits for the user in its chat.")
	h.becomes(first, blocked)
	h.becomes(top, blocked)
	assert.Equal(t, running, h.get(second).GetStatus(), "the others go on")
	assert.Equal(t, question, h.get(first).GetBlockedReason())
	assert.Empty(t, h.get(top).GetBlockedReason(), "what blocks a sub-task is its own")
	_, err = h.agents.Block(t.Context(), h.owner, sessions[1], " ")
	refuses(t, err, "the reason is empty")

	h.answer(sessions[0])
	h.hears(driver, "“First” ("+first+") goes on")
	h.becomes(top, running)
	assert.Empty(t, h.get(first).GetBlockedReason(), "it is answered")

	// An agent that waits for a permission, or fails, blocks too, until it works again.
	h.asks(sessions[1], true)
	h.hears(driver, "“Second” ("+second+") is blocked: its agent waits for the user in its chat.")
	h.becomes(second, blocked)
	h.asks(sessions[1], false)
	h.hears(driver, "“Second” ("+second+") goes on")
	h.says(sessions[1], failed)
	h.hears(driver, "“Second” ("+second+") is blocked: its agent failed.")
	h.says(sessions[1], working)
	h.becomes(second, running)

	// One that stops without a word waits for the user too, which the orchestrator need not know.
	h.says(sessions[1], waiting)
	h.becomes(second, blocked)
	assert.Equal(t, 1, h.heard(driver, "“Second” ("+second+") is blocked: its agent waits"))

	// The orchestrator blocks the task itself.
	h.says(sessions[1], working)
	h.becomes(top, running)
	_, err = h.agents.Block(t.Context(), h.owner, driver, question)
	require.NoError(t, err)
	assert.Equal(t, blocked, h.get(top).GetStatus())
	h.answer(driver)
	h.becomes(top, running)
	h.says(driver, failed)
	h.becomes(top, blocked)
	h.says(driver, working)
	h.becomes(top, running)
}

// answer has the user write in a session of a task, as the service of the sessions does.
func (h *harness) answer(sessionID string) {
	h.t.Helper()
	sess, err := h.repo.Get(h.t.Context(), h.owner, sessionID)
	require.NoError(h.t, err)
	require.NoError(h.t, h.store.WithTx(h.t.Context(), func(ctx context.Context, tx store.Tx) error {
		_, err := taskservice.NewLinks().Answered(ctx, tx, h.owner, sessionID, sess.GetTaskId())
		return err
	}))
	h.says(sessionID, working)
	h.wrote(sessionID)
}

// wrote publishes a message of the user in a session.
func (h *harness) wrote(sessionID string) {
	h.bus.Publish(h.owner, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: &hubloov1.Event{
		Change: &hubloov1.Event_Item{Item: &hubloov1.Item{Id: "itm_1", SessionId: sessionID, Content: &hubloov1.Item_UserMessage{
			UserMessage: &hubloov1.UserMessage{Text: "Go on."},
		}}},
	}}})
}

// asks has an agent wait for the user to allow a tool, or not any more.
func (h *harness) asks(sessionID string, waits bool) {
	h.t.Helper()
	s, err := h.repo.Get(h.t.Context(), h.owner, sessionID)
	require.NoError(h.t, err)
	s.State, s.PendingPermissions = working, nil
	if waits {
		s.State, s.PendingPermissions = waiting, []*hubloov1.PermissionRequest{{RequestId: "per_1"}}
	}
	require.NoError(h.t, h.repo.Update(h.t.Context(), h.owner, s))
	h.sessions.changed(h.owner, sessionID)
}

func TestAnAgentWhoseTestsRunInTheBackgroundIsNotBlocked(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	h.says(driver, waiting)
	one := h.does(driver, first)[0]
	// quiet has the agent end its turn a minute ago, its work in the background going on or not.
	quiet := func(behind bool) {
		t.Helper()
		h.insp.mu.Lock()
		h.insp.behind[one] = behind
		h.insp.mu.Unlock()
		sess, err := h.repo.Get(t.Context(), h.owner, one)
		require.NoError(t, err)
		sess.State = waiting
		require.NoError(t, h.repo.UpdateAt(t.Context(), h.owner, sess, time.Now().Add(-time.Minute)))
		h.sessions.changed(h.owner, one)
	}

	quiet(true)
	time.Sleep(50 * time.Millisecond)
	assert.Equal(t, running, h.get(first).GetStatus())
	assert.Equal(t, running, h.get(top).GetStatus())
	_, err := h.agents.Block(t.Context(), h.owner, one, question)
	require.NoError(t, err)
	assert.Equal(t, blocked, h.get(first).GetStatus(), "its question waits for the user all the same")
	h.answer(one)
	h.becomes(first, running)

	quiet(false)
	h.becomes(first, blocked)
}

func TestAnAgentAskedForChangesMayAskTheUser(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first, second := h.create(top, "First", ""), h.create(top, "Second", "")
	h.create(top, "Third", "")
	driver := h.launch(top, agents)
	sessions := h.does(driver, first, second)
	_, err := h.agents.Finish(t.Context(), h.owner, sessions[0])
	require.NoError(t, err)
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, first, true)
	require.NoError(t, err)
	_, err = h.agents.Message(t.Context(), h.owner, driver, first, "Close the file.")
	require.NoError(t, err)
	h.hears(sessions[0], "Close the file.")

	_, err = h.agents.Block(t.Context(), h.owner, sessions[0], question)
	require.NoError(t, err)

	assert.Equal(t, blocked, h.get(first).GetStatus(), "the user sees where the question is")
	h.hears(driver, "“First” ("+first+") is blocked")
	h.answer(sessions[0])
	h.becomes(first, running)
	_, err = h.agents.Finish(t.Context(), h.owner, sessions[0])
	require.NoError(t, err)
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, first, true)
	require.NoError(t, err)
	assert.Equal(t, done, h.get(first).GetStatus())

	// One whose sub-task the user put back to do has none.
	h.set(second, todo)
	_, err = h.agents.Block(t.Context(), h.owner, sessions[1], question)
	refuses(t, err, "nothing to block")
}

func TestTheAnswerToTheOrchestratorLeavesTheQuestionOfASubtask(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	one := h.does(driver, first)[0]
	for _, sessionID := range []string{one, driver} {
		_, err := h.agents.Block(t.Context(), h.owner, sessionID, question)
		require.NoError(t, err)
	}

	h.answer(driver)
	assert.Equal(t, blocked, h.get(top).GetStatus(), "the sub-task still waits")
	h.answer(one)

	h.becomes(first, running)
	h.becomes(top, running)
	_, err := h.agents.Finish(t.Context(), h.owner, one)
	require.NoError(t, err)
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, first, true)
	require.NoError(t, err)
	assert.Equal(t, review, h.get(top).GetStatus(), "nothing keeps the execution from its end")
}

func TestASubtaskIsFinishedOnceItsCriteriaAreMet(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	met := h.criterion(first, "The route answers")
	whole := h.criterion(top, "The whole works")
	driver := h.launch(top, agents)
	one := h.does(driver, first)[0]

	_, err := h.agents.Finish(t.Context(), h.owner, one)
	refuses(t, err, "- The route answers ("+met+")")
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, first, true)
	refuses(t, err, "is not finished")
	h.meets(first, met)
	_, err = h.agents.Finish(t.Context(), h.owner, one)
	require.NoError(t, err)

	// The task waits for the proof of its own criterion, and says which.
	merged, err := h.agents.MarkMerged(t.Context(), h.owner, driver, first, true)
	require.NoError(t, err)
	assert.Contains(t, merged, "these criteria have no proof")
	assert.Contains(t, merged, "- The whole works")
	assert.Equal(t, blocked, h.get(top).GetStatus())
	h.meets(top, whole)
	h.becomes(top, review)
	h.hears(driver, "The execution is over")
	assert.Equal(t, 0, h.heard(driver, "have no proof"), "it was told with the answer")
}

func TestTheAgentsOfAnExecutionWriteToEachOther(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first, second, third := h.create(top, "First", ""), h.create(top, "Second", ""), h.create(top, "Third", "")
	driver := h.launch(top, agents)
	sessions := h.does(driver, first, second)

	said, err := h.agents.Message(t.Context(), h.owner, sessions[0], second, "Which name does the route take?")
	require.NoError(t, err)
	assert.Equal(t, "The message is sent.", said)

	heard := h.hears(sessions[1], "The agent of “First” ("+first+") writes to you:\n\nWhich name does the route take?")
	assert.Equal(t, "First", heard.from)
	for _, to := range []string{"orchestrator", top} {
		_, err = h.agents.Message(t.Context(), h.owner, sessions[1], to, "Told "+to)
		require.NoError(t, err)
		h.hears(driver, "Told "+to)
	}
	for to, why := range map[string]string{third: "No agent answers", "someone": "No agent answers", first: "That is you."} {
		_, err = h.agents.Message(t.Context(), h.owner, sessions[0], to, "Hello")
		refuses(t, err, why)
	}
	_, err = h.agents.Message(t.Context(), h.owner, sessions[0], second, " ")
	refuses(t, err, "empty")
	_, err = h.agents.Message(t.Context(), h.owner, "ses_other", second, "Hello")
	refuses(t, err, "The execution is over")
	kept := h.messages(top)
	assert.Contains(t, texts(kept), "The agent of “First” ("+first+") writes to you:\n\nWhich name does the route take?")
}

func (h *harness) messages(taskID string) (kept []taskrun.Message) {
	h.t.Helper()
	require.NoError(h.t, h.store.Read(h.t.Context(), func(ctx context.Context, tx store.Tx) (err error) {
		kept, err = tx.Executions().Messages(ctx, h.owner, taskID)
		return err
	}))
	return kept
}

func texts(messages []taskrun.Message) []string {
	out := make([]string, len(messages))
	for i, m := range messages {
		out[i] = m.Text
	}
	return out
}

func TestWhatTheOrchestratorMayNotStart(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	second := h.create(top, "Second", "", first)
	driver := h.launch(top, agents)
	one := h.does(driver, first)[0]
	for taskID, why := range map[string]string{
		"tsk_gone": "is not a sub-task of", top: "is not a sub-task of", first: "was started already", second: "still waits for “First”",
	} {
		_, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: taskID}})
		refuses(t, err, why)
	}
	h.create(second, "Leaf", "")
	_, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: second}})
	refuses(t, err, "holds sub-tasks")
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, "tsk_gone", false)
	refuses(t, err, "is not a sub-task of this execution")
	_, err = h.agents.Finish(t.Context(), h.owner, driver)
	refuses(t, err, "You do no sub-task")
	_, err = h.agents.FinishReview(t.Context(), h.owner, one, "")
	refuses(t, err, "No review is asked of you")
	_, err = h.agents.Finish(t.Context(), h.owner, one)
	require.NoError(t, err)
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, first, true)
	require.NoError(t, err)
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, first, true)
	refuses(t, err, "The execution is over")
}

func TestOneChatDoesTheSubtasksOneAfterTheOther(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride", "/work/api")
	first, second := h.create(top, "First", ""), h.create(top, "Second", "")
	met := h.criterion(first, "It answers")

	driver := h.launch(top, inChat)

	h.hears(driver, "You do the sub-tasks yourself in this chat", "Ready to start: “First”")
	assert.Equal(t, "Share a ride", h.sessions.opened[0].Title)
	_, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: first}, {TaskID: second}})
	refuses(t, err, "one after the other")
	started, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: first}})
	require.NoError(t, err)
	assert.Contains(t, started, "Do it now.")
	_, err = h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: second}})
	refuses(t, err, "one after the other")

	// Its question blocks the sub-task it does.
	_, err = h.agents.Block(t.Context(), h.owner, driver, question)
	require.NoError(t, err)
	assert.Equal(t, blocked, h.get(first).GetStatus())
	assert.Equal(t, blocked, h.get(top).GetStatus())
	h.answer(driver)
	h.becomes(first, running)
	h.becomes(top, running)

	h.records(top, "acme/api", 1)
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, first, false)
	refuses(t, err, "It answers")
	h.meets(first, met)
	merged, err := h.agents.MarkMerged(t.Context(), h.owner, driver, first, false)
	require.NoError(t, err)
	assert.Contains(t, merged, "Ready to start: “Second” ("+second+").", "it is told again what is left")
	assert.Equal(t, done, h.get(first).GetStatus())
	_, err = h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: second}})
	require.NoError(t, err)
	merged, err = h.agents.MarkMerged(t.Context(), h.owner, driver, second, false)
	require.NoError(t, err)
	assert.Contains(t, merged, "call start_review")
	assert.Len(t, h.sessions.opened, 1, "no other session was opened")
	assert.Equal(t, 1, h.heard(driver, ""), "it is told nothing it did itself")

	url := pullOf("acme/api", 1)
	_, err = h.agents.StartReview(t.Context(), h.owner, driver, url)
	require.NoError(t, err)
	var reader string
	require.Eventually(t, func() bool {
		reader = h.executions(top)[0].Review(url).SessionID
		return reader != ""
	}, waitFor, 1e6)
	_, err = h.agents.FinishReview(t.Context(), h.owner, reader, "main.go:3 leaks")
	require.NoError(t, err)
	asks := h.hears(driver, "asks for changes. Make them here and push them, then call start_review.", "main.go:3 leaks")
	assert.NotContains(t, asks.text, "message_agent", "there is no other agent to give them to")
}
