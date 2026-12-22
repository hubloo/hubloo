package taskrunservice_test

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskrun/runtools"
	"github.com/hubloo/hubloo/internal/taskrunservice"
	"github.com/hubloo/hubloo/internal/taskservice"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/internal/worksite"
	worksitefolder "github.com/hubloo/hubloo/internal/worksite/folder"
)

func TestAnExecutionGoesOnAfterARestartWhereItStood(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first, second := h.create(top, "First", ""), h.create(top, "Second", "")
	third := h.create(top, "Third", "", first)
	driver := h.launch(top, agents)
	sessions := h.does(driver, first, second)
	before := h.heard(driver, "")

	// The service stops with a message no agent was given yet.
	h.stop()
	h.sessions.mu.Lock()
	h.sessions.tellErr = nil
	h.sessions.mu.Unlock()
	_, err := h.agents.Finish(t.Context(), h.owner, sessions[0])
	require.NoError(t, err)
	assert.Zero(t, h.heard(driver, "is finished"))

	h.start()

	h.hears(driver, "“First” ("+first+") is finished")
	h.records(top, "acme/api", 1)
	merged, err := h.agents.MarkMerged(t.Context(), h.owner, driver, first, false)
	require.NoError(t, err)
	assert.Contains(t, merged, "Ready to start: “Third” ("+third+").")
	h.does(driver, third)
	assert.Equal(t, before+1, h.heard(driver, ""), "it is told only what it was not")
	assert.Equal(t, 1, h.heard(sessions[1], ""), "and so are the others")
	assert.Equal(t, running, h.get(second).GetStatus())
}

func TestWhatWasCutShortByAStopIsTakenUpAgain(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	h.stop()

	// The orchestrator started a sub-task, and no session was opened for it.
	_, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: first}})
	require.NoError(t, err)
	// Another task was being launched, and the settings of its session are lost.
	lost := h.create("", "Lost", "/work/api")
	sub := h.create(lost, "Sub-task", "")
	h.set(lost, running)
	require.NoError(t, h.store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
		return tx.Executions().Create(ctx, h.owner, &taskrun.Execution{
			TaskID: lost, Mode: agents, State: goes, Parts: []*taskrun.Part{{TaskID: sub, State: taskrun.PartWaiting}},
		})
	}))

	h.start()

	require.Eventually(t, func() bool { return h.get(first).GetSessionId() != "" }, waitFor, time.Millisecond)
	h.hears(h.get(first).GetSessionId(), "Do the sub-task “First”")
	assert.Equal(t, todo, h.get(lost).GetStatus())
	assert.Nil(t, h.get(lost).GetExecution())
}

func TestTakingATaskOutOfRunningStopsItsAgents(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first, second := h.create(top, "First", ""), h.create(top, "Second", "")
	third := h.create(top, "Third", "", first)
	driver := h.launch(top, agents)
	sessions := h.does(driver, first, second)
	small := h.chat(top, panel, "")
	// The orchestrator did not read its last message yet.
	_, err := h.agents.Message(t.Context(), h.owner, sessions[0], "orchestrator", "Which name?")
	require.NoError(t, err)
	unread := h.hears(driver, "Which name?")
	h.sessions.mu.Lock()
	h.sessions.queued[unread.id] = true
	h.sessions.mu.Unlock()
	h.delivered(unread.id)

	it := h.set(top, todo)

	assert.Equal(t, todo, it.GetStatus())
	assert.Equal(t, ended, it.GetExecution().GetState())
	for _, id := range []string{first, second, third} {
		assert.Equal(t, todo, h.get(id).GetStatus())
	}
	h.sessions.mu.Lock()
	assert.ElementsMatch(t, append([]string{driver}, sessions...), h.sessions.interrupted)
	assert.NotContains(t, h.sessions.interrupted, small)
	assert.Equal(t, []string{unread.id}, h.sessions.withdrawn)
	h.sessions.mu.Unlock()
	assert.Zero(t, h.heard(driver, "The user stopped the execution"), "no agent the user stopped is woken")

	// The next message of the user in its chat gives it what it did not read.
	h.wrote(driver)
	h.hears(driver, "The user stopped the execution", "what was not merged stays on its branch")
	require.Eventually(t, func() bool { return h.heard(driver, "Which name?") == 2 }, waitFor, time.Millisecond)
	h.wrote(sessions[0])

	// The next launch takes up the branch, and says where the work of before is.
	again := h.launch(top, agents)
	one := h.does(again, first)[0]
	h.hears(one, "Another agent began it on the branch colony/"+sessions[0]+": take what is worth keeping.")
}

// delivered waits until a message is recorded as given.
func (h *harness) delivered(messageID string) {
	h.t.Helper()
	require.Eventually(h.t, func() bool {
		undelivered := false
		require.NoError(h.t, h.store.Read(h.t.Context(), func(ctx context.Context, tx store.Tx) error {
			left, err := tx.Executions().Undelivered(ctx, h.owner)
			for _, m := range left {
				undelivered = undelivered || m.ID == messageID
			}
			return err
		}))
		return !undelivered
	}, waitFor, time.Millisecond)
}

// chat opens a session of a task for the user, on a branch when it has one.
func (h *harness) chat(taskID string, role hubloov1.TaskRole, branch string) string {
	h.t.Helper()
	s := &hubloov1.Session{Cwd: "/work/api", TaskId: taskID, TaskRole: role, State: working}
	if branch != "" {
		s.Worksite = &hubloov1.Worksite{Provider: "colony", Name: branch, Repository: "acme/api", Dir: "/envs/" + branch, Branch: branch}
	}
	require.NoError(h.t, h.repo.Create(h.t.Context(), h.owner, s))
	return s.GetId()
}

func TestTakingASubtaskOutOfRunningHoldsIt(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first, second := h.create(top, "First", ""), h.create(top, "Second", "")
	driver := h.launch(top, agents)
	sessions := h.does(driver, first, second)

	assert.Equal(t, todo, h.set(first, todo).GetStatus())

	h.hears(driver, "“First” ("+first+") was put back to do on the branch colony/"+sessions[0])
	h.sessions.mu.Lock()
	assert.Equal(t, []string{sessions[0]}, h.sessions.interrupted, "the others go on")
	h.sessions.mu.Unlock()
	assert.Equal(t, running, h.get(top).GetStatus())
	_, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: first}})
	refuses(t, err, "starts once the user resumes")

	// The resume has the same agent take it up again.
	_, err = h.runs.ResumeExecution(t.Context(), h.owner, top)
	require.NoError(t, err)
	_, err = h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: first, Note: "The name is decided."}})
	require.NoError(t, err)
	h.hears(sessions[0], "The execution goes on: take “First”", "The orchestrator adds: The name is decided.")
	assert.Len(t, h.sessions.opened, 3)

	// One the user blocks waits for their message, and one they finish has its work gathered.
	assert.Equal(t, blocked, h.set(first, blocked).GetStatus())
	h.hears(driver, "“First” ("+first+") is blocked")
	h.says(sessions[0], working)
	assert.Equal(t, blocked, h.get(first).GetStatus())
	h.answer(sessions[0])
	h.becomes(top, running)
	assert.Equal(t, done, h.set(second, done).GetStatus())
	h.hears(driver, "“Second” ("+second+") is finished on the branch colony/"+sessions[1])
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, second, true)
	require.NoError(t, err)
}

func TestAStatusThatStopsNothing(t *testing.T) {
	h := setUp(t)
	alone := h.create("", "Alone", "")
	assert.Equal(t, running, h.set(alone, running).GetStatus())
	doing := h.chat(alone, chat, "")
	early := h.chat(alone, chat, "")
	h.says(early, starting)

	it, err := h.runs.UpdateTask(t.Context(), h.owner, &hubloov1.UpdateTaskRequest{TaskId: alone, Title: new(string)})
	require.ErrorIs(t, err, taskservice.ErrInvalidArgument)
	assert.Nil(t, it)
	_, err = h.runs.UpdateTask(t.Context(), h.owner, &hubloov1.UpdateTaskRequest{TaskId: "tsk_gone", Status: todo.Enum()})
	require.Error(t, err)
	_, err = h.runs.UpdateTask(t.Context(), h.owner, &hubloov1.UpdateTaskRequest{TaskId: alone, Status: hubloov1.TaskStatus(42).Enum()})
	require.ErrorIs(t, err, taskservice.ErrInvalidArgument)
	h.set(alone, running)
	h.sessions.mu.Lock()
	assert.Empty(t, h.sessions.interrupted)
	h.sessions.mu.Unlock()

	// A task done without an execution stops the chats that do it, started or not.
	h.set(alone, review)
	h.sessions.mu.Lock()
	assert.Equal(t, []string{doing}, h.sessions.interrupted)
	assert.Equal(t, []string{early}, h.sessions.stopped)
	h.sessions.mu.Unlock()
	h.set(alone, done)
}

func TestTheUserHasAnAgentStopTheOthers(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	one := h.does(driver, first)[0]
	small := h.chat(top, panel, "")
	by := taskservice.Agent{UserID: h.owner, SessionID: small, TaskID: top, Role: panel}

	_, err := h.byUser.Update(t.Context(), by, taskservice.Change{TaskID: "tsk_gone", Status: todo.Enum()})
	require.ErrorIs(t, err, taskservice.ErrRefused)
	_, err = h.byUser.Update(t.Context(), by, taskservice.Change{Status: hubloov1.TaskStatus(42).Enum()})
	require.ErrorIs(t, err, taskservice.ErrInvalidArgument)
	title := "Task, again"
	_, err = h.byUser.Update(t.Context(), by, taskservice.Change{Title: &title, Revision: 1})
	require.NoError(t, err)
	_, err = h.byUser.Update(t.Context(), by, taskservice.Change{Status: todo.Enum()})
	require.NoError(t, err)

	require.Eventually(t, func() bool {
		h.sessions.mu.Lock()
		defer h.sessions.mu.Unlock()
		return len(h.sessions.interrupted) == 2
	}, waitFor, time.Millisecond)
	h.sessions.mu.Lock()
	assert.ElementsMatch(t, []string{driver, one}, h.sessions.interrupted)
	h.sessions.mu.Unlock()
	assert.Equal(t, ended, h.get(top).GetExecution().GetState())
	assert.Equal(t, todo, h.get(first).GetStatus())
}

func TestWithoutColonyTheAgentsShareTheFolder(t *testing.T) {
	for name, colony := range map[string]*environments{
		"not served": {}, "failing": {served: "/work", failing: true},
	} {
		t.Run(name, func(t *testing.T) {
			h := setUp(t)
			h.colony.mu.Lock()
			h.colony.served, h.colony.failing = colony.served, colony.failing
			h.colony.mu.Unlock()
			top := h.create("", "Task", "/work/notes")
			first, second := h.create(top, "First", ""), h.create(top, "Second", "")

			driver := h.launch(top, agents)

			h.hears(driver, "- github.com/acme/notes: /work/notes, the folder of the user, without a branch for the task.",
				"leave the branch it is on, and what they did not commit, as they are.", "Its agents start there at the same time")
			sessions := h.does(driver, first, second)
			for _, sessionID := range sessions {
				order := h.hears(sessionID, "Other agents work in this folder at the same time as you")
				assert.NotContains(t, order.text, "branch of the task", "hubloo prepares no branch")
				sess, err := h.repo.Get(t.Context(), h.owner, sessionID)
				require.NoError(t, err)
				assert.Nil(t, sess.GetWorksite())
				_, err = h.agents.Finish(t.Context(), h.owner, sessionID)
				require.NoError(t, err)
			}
			_, err := h.agents.MarkMerged(t.Context(), h.owner, driver, first, false)
			require.NoError(t, err, "no pull request is asked for")
			// One they open is reviewed as any other.
			url := h.records(top, "acme/notes", 2)
			merged, err := h.agents.MarkMerged(t.Context(), h.owner, driver, second, false)
			require.NoError(t, err)
			assert.Contains(t, merged, "Nothing is left to gather for "+url)
			assert.Equal(t, running, h.get(top).GetStatus())
			_, err = h.agents.StartReview(t.Context(), h.owner, driver, url)
			require.NoError(t, err)
			var reader string
			require.Eventually(t, func() bool {
				reader = h.executions(top)[0].Review(url).SessionID
				return reader != ""
			}, waitFor, time.Millisecond)
			h.hears(reader, "Review the pull request "+url, "which may be on another branch than the pull request")
			_, err = h.agents.FinishReview(t.Context(), h.owner, reader, "")
			require.NoError(t, err)
			assert.Equal(t, review, h.get(top).GetStatus())
		})
	}
}

func TestWithoutColonyAPullRequestIsReviewedOnceAllItsWorkIsThere(t *testing.T) {
	for name, c := range map[string]struct{ remote, repository string }{
		"the repository of the folder": {remote: "github.com/acme/notes", repository: "acme/notes"},
		"a folder without a remote":    {repository: "acme/notes"},
		"a fork":                       {remote: "github.com/lina/notes", repository: "acme/notes"},
	} {
		t.Run(name, func(t *testing.T) {
			h := setUp(t)
			h.colony.mu.Lock()
			h.colony.served = ""
			h.colony.mu.Unlock()
			top := h.create("", "Task", "/work/notes")
			_, err := h.tasks.UpdateTask(t.Context(), h.owner, &hubloov1.UpdateTaskRequest{TaskId: top, Folders: &hubloov1.TaskFolders{
				Folders: []*hubloov1.TaskFolder{{Name: "notes", Path: "/work/notes", Remote: c.remote}},
			}})
			require.NoError(t, err)
			first, second := h.create(top, "First", ""), h.create(top, "Second", "")
			driver := h.launch(top, inChat)
			url := h.records(top, c.repository, 1)
			does := func(taskID string) string {
				t.Helper()
				_, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: taskID}})
				require.NoError(t, err)
				merged, err := h.agents.MarkMerged(t.Context(), h.owner, driver, taskID, false)
				require.NoError(t, err)
				return merged
			}
			approves := func() {
				t.Helper()
				_, err := h.agents.StartReview(t.Context(), h.owner, driver, url)
				require.NoError(t, err)
				var reader string
				require.Eventually(t, func() bool {
					reader = h.executions(top)[0].Review(url).SessionID
					return reader != ""
				}, waitFor, time.Millisecond)
				_, err = h.agents.FinishReview(t.Context(), h.owner, reader, "")
				require.NoError(t, err)
			}

			assert.NotContains(t, does(first), "start_review", "another sub-task is left")
			approves()
			assert.Contains(t, does(second), "Nothing is left to gather for "+url, "it changed since it was approved")
			assert.Equal(t, running, h.get(top).GetStatus())
			approves()
			assert.Equal(t, review, h.get(top).GetStatus())
		})
	}
}

func TestAnAgentColonyFailsForSharesTheFolder(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	h.colony.mu.Lock()
	h.colony.failing = true
	h.colony.mu.Unlock()

	one := h.does(driver, first)[0]

	order := h.hears(one, "Do the sub-task")
	assert.Contains(t, order.text, "Other agents work in this folder")
	assert.NotContains(t, order.text, "a branch of your own", "it would rebase the checkout of the user")
	h.sessions.mu.Lock()
	defer h.sessions.mu.Unlock()
	assert.Contains(t, h.sessions.instructions[one], "Other agents work in this folder")
}

func TestAChatOnASubtaskStartsFromTheBranchOfTheTaskAndIsGathered(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first, hand := h.create(top, "First", ""), h.create(top, "By hand", "")
	place := func(taskID string) (worksite.Placed, bool) {
		placed, ours, err := h.sessions.folders.Place(t.Context(), h.owner,
			&hubloov1.Session{Id: "ses_chat", TaskId: taskID, TaskRole: chat, Cwd: "/work/api"}, worksite.Request{Name: "ses_chat", Folder: "/work/api"})
		require.NoError(t, err)
		return placed, ours
	}
	_, ours := place(hand)
	assert.False(t, ours, "as any chat before an execution")
	h.set(hand, running)
	driver := h.launch(top, agents)
	placed, ours := place(hand)
	assert.True(t, ours)
	assert.Equal(t, "colony/ses_chat", placed.Site.Branch)
	_, ours = place(top)
	assert.False(t, ours, "one on the task itself starts as any chat")

	opened := h.chat(hand, chat, "colony/by-hand")
	h.chat(hand, chat, "")
	h.set(hand, done)

	h.hears(driver, "“By hand” ("+hand+") is finished on the branch colony/by-hand of acme/api")
	h.records(top, "acme/api", 1)
	one := h.does(driver, first)[0]
	_, err := h.agents.Finish(t.Context(), h.owner, one)
	require.NoError(t, err)
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, first, false)
	require.NoError(t, err)
	assert.Equal(t, running, h.get(top).GetStatus(), "the work done by hand is not gathered")
	merged, err := h.agents.MarkMerged(t.Context(), h.owner, driver, hand, false)
	require.NoError(t, err)
	assert.Contains(t, merged, "call start_review")
	assert.Equal(t, opened, h.executions(top)[0].Part(hand).SessionID)
}

func TestABranchLeftForAnotherIsNeverGathered(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	hand, first := h.create(top, "By hand", ""), h.create(top, "First", "")
	h.chat(hand, chat, "colony/discussed")
	h.chat(hand, chat, "colony/done")
	h.set(hand, done)
	driver := h.launch(top, agents)
	h.hears(driver, "“By hand” ("+hand+") is finished on the branch colony/done")
	_, err := h.agents.MarkMerged(t.Context(), h.owner, driver, hand, true)
	require.NoError(t, err)

	// The user sets done what an agent began, and stops the execution before its work is gathered.
	one := h.does(driver, first)[0]
	h.set(first, done)
	h.hears(driver, "“First” ("+first+") is finished on the branch colony/"+one)
	h.set(top, todo)
	h.create(top, "Added", "")

	again := h.launch(top, agents)

	said := h.hears(again, "The user launched the execution").text
	assert.NotContains(t, said, "“By hand”", "it is gathered already")
	assert.Contains(t, said, "“First” ("+first+") is finished on the branch colony/"+one)
}

func TestTheDriverWorksInTheSiteOfEachProject(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "")
	first := h.create(top, "First", "/work/api")
	h.create(top, "Second", "/work/app")
	driver := h.launch(top, agents)
	sess, err := h.repo.Get(t.Context(), h.owner, driver)
	require.NoError(t, err)

	dirs, err := h.sessions.folders.Additional(t.Context(), h.owner, sess)
	require.NoError(t, err)
	assert.Equal(t, sessionservice.OtherFolders{Works: []string{"/envs/" + driver + "-2"}}, dirs)

	one := h.does(driver, first)[0]
	sess, err = h.repo.Get(t.Context(), h.owner, one)
	require.NoError(t, err)
	dirs, err = h.sessions.folders.Additional(t.Context(), h.owner, sess)
	require.NoError(t, err)
	assert.Empty(t, dirs)
	dirs, err = h.sessions.folders.Additional(t.Context(), h.owner, &hubloov1.Session{Id: "ses_none", TaskRole: orchestrator})
	require.NoError(t, err)
	assert.Empty(t, dirs)
	for _, role := range []hubloov1.TaskRole{panel, orchestrator, reviewer} {
		_, ours, err := h.sessions.folders.Place(t.Context(), h.owner,
			&hubloov1.Session{Id: "ses_none", TaskId: h.create("", "Bare", ""), TaskRole: role}, worksite.Request{Name: "ses_none"})
		require.NoError(t, err)
		assert.False(t, ours, role)
	}
	_, _, err = h.sessions.folders.Place(t.Context(), h.owner,
		&hubloov1.Session{Id: "ses_none", TaskId: "tsk_gone", TaskRole: worker}, worksite.Request{Name: "ses_none"})
	require.Error(t, err)
}

func TestAChatIsGivenTheOtherFoldersOfItsTaskAsTheyAre(t *testing.T) {
	h := setUp(t)
	root, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	api, app := filepath.Join(root, "api"), filepath.Join(root, "app")
	require.NoError(t, os.Mkdir(api, 0o700))
	require.NoError(t, os.Mkdir(app, 0o700))
	h.colony.mu.Lock()
	h.colony.served = root
	h.colony.mu.Unlock()
	top := h.create("", "Task", api)
	h.create(top, "The app", app)
	h.create(top, "Gone", filepath.Join(root, "gone"))

	for role, want := range map[hubloov1.TaskRole][]string{chat: {app}, panel: {app}, worker: nil, reviewer: nil} {
		dirs, err := h.sessions.folders.Additional(t.Context(), h.owner, &hubloov1.Session{Id: "ses_1", TaskId: top, TaskRole: role, Cwd: api})
		require.NoError(t, err)
		assert.Equal(t, sessionservice.OtherFolders{Reads: want}, dirs, "%s never works in them", role)
	}
	h.colony.mu.Lock()
	assert.Empty(t, h.colony.made, "no worksite is prepared for them")
	h.colony.mu.Unlock()
	_, err = h.sessions.folders.Additional(t.Context(), h.owner, &hubloov1.Session{Id: "ses_1", TaskId: "tsk_gone", TaskRole: chat})
	require.ErrorIs(t, err, task.ErrNotFound)
}

func TestAProjectAddedSinceTheLaunchGetsOneSite(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	h.does(driver, first)
	h.says(driver, waiting)
	added, other := h.create(top, "Added", "/work/app"), h.create(top, "Other", "/work/app")

	_, err := h.runs.ResumeExecution(t.Context(), h.owner, top)
	require.NoError(t, err)

	h.hears(driver, "- github.com/acme/app: /envs/"+driver+"-2, on colony/"+driver+"-2, the branch of the task.",
		"Ready to start: “Added” ("+added+"), “Other” ("+other+").")
	h.sessions.mu.Lock()
	assert.Equal(t, []string{driver}, h.sessions.stopped, "its agent starts again with the folder")
	h.sessions.mu.Unlock()
	sess, err := h.repo.Get(t.Context(), h.owner, driver)
	require.NoError(t, err)
	dirs, err := h.sessions.folders.Additional(t.Context(), h.owner, sess)
	require.NoError(t, err)
	assert.Equal(t, []string{"/envs/" + driver + "-2"}, dirs.Works)

	// Both work on a branch of their own from the one site of their project.
	sessions := h.does(driver, added, other)
	for _, sessionID := range sessions {
		h.hears(sessionID, "started from colony/"+driver+"-2, the branch of the task")
		sess, err := h.repo.Get(t.Context(), h.owner, sessionID)
		require.NoError(t, err)
		assert.Equal(t, "acme/app", sess.GetWorksite().GetRepository())
		assert.Equal(t, "colony/"+sessionID, sess.GetWorksite().GetBranch())
	}
	assert.Len(t, h.executions(top)[0].Sites, 2)
	h.colony.mu.Lock()
	assert.Len(t, h.colony.made, 5, "two for the task, and one for each sub-task")
	h.colony.mu.Unlock()
	_, err = h.agents.Finish(t.Context(), h.owner, sessions[0])
	require.NoError(t, err)
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, added, false)
	refuses(t, err, "no open pull request in acme/app yet: push colony/"+driver+"-2")
}

func TestTheOneChatIsToldOfAProjectAddedSinceTheLaunch(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, inChat)
	_, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: first}})
	require.NoError(t, err)
	added := h.create(top, "Added", "/work/app")

	_, err = h.runs.ResumeExecution(t.Context(), h.owner, top)
	require.NoError(t, err)

	h.hears(driver, "- github.com/acme/app: /envs/"+driver+"-2, on colony/"+driver+"-2", "Ready to start: “Added” ("+added+").")
	h.sessions.mu.Lock()
	assert.Empty(t, h.sessions.stopped, "an agent at work goes on")
	h.sessions.mu.Unlock()
}

func TestASubtaskNoAgentCanWorkInGoesBackToDo(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	h.sessions.mu.Lock()
	h.sessions.openErr = sessionservice.ErrInvalidArgument
	h.sessions.mu.Unlock()

	_, err := h.agents.StartSubtasks(t.Context(), h.owner, driver, []runtools.Start{{TaskID: first}})
	require.NoError(t, err)

	h.hears(driver, "“First” ("+first+") could not start: no agent can work in /work/api.")
	assert.Equal(t, todo, h.get(first).GetStatus())
}

func TestAPullRequestNoAgentCanReadIsStillToReview(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	h.create(top, "First", "")
	driver := h.launch(top, agents)
	url := h.records(top, "acme/api", 1)
	h.sessions.mu.Lock()
	h.sessions.openErr = sessionservice.ErrInvalidArgument
	h.sessions.mu.Unlock()

	_, err := h.agents.StartReview(t.Context(), h.owner, driver, url)
	require.NoError(t, err)

	h.hears(driver, url+" could not be read: no agent can work in /work/api.")
	h.says(driver, waiting)
	h.becomes(top, blocked)
	h.sessions.mu.Lock()
	h.sessions.openErr = nil
	h.sessions.mu.Unlock()
	_, err = h.agents.StartReview(t.Context(), h.owner, driver, url)
	require.NoError(t, err, "it is asked again")
}

func TestTheSessionsOfAnExecutionAreArchivedTogether(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "")
	first, second := h.create(top, "First", "/work/api"), h.create(top, "Second", "/work/app")
	driver := h.launch(top, agents)
	sessions := h.does(driver, first, second)
	urls := []string{h.records(top, "acme/api", 1), h.records(top, "acme/app", 1)}
	for i, id := range []string{first, second} {
		_, err := h.agents.Finish(t.Context(), h.owner, sessions[i])
		require.NoError(t, err)
		_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, id, false)
		require.NoError(t, err)
	}
	readers := make([]string, len(urls))
	for i, url := range urls {
		_, err := h.agents.StartReview(t.Context(), h.owner, driver, url)
		require.NoError(t, err)
		require.Eventually(t, func() bool {
			readers[i] = h.executions(top)[0].Review(url).SessionID
			return readers[i] != ""
		}, waitFor, time.Millisecond)
		h.hears(readers[i], "Review the pull request")
		_, err = h.agents.FinishReview(t.Context(), h.owner, readers[i], "")
		require.NoError(t, err)
	}
	require.Equal(t, review, h.get(top).GetStatus())

	// The number of a pull request says nothing of its repository.
	h.insp.mu.Lock()
	h.insp.pulls[driver] = &hubloov1.PullRequest{Number: 1, State: hubloov1.PullRequestState_PULL_REQUEST_STATE_MERGED}
	h.insp.mu.Unlock()
	h.insp.merged(h.owner, driver)
	h.insp.merged(h.owner, "ses_other")
	e := h.executions(top)[0]
	assert.True(t, e.Review(urls[0]).Merged)
	assert.False(t, e.Review(urls[1]).Merged)
	h.set(top, done)
	time.Sleep(20 * time.Millisecond)
	assert.False(t, h.executions(top)[0].Archived, "a pull request is still open")

	h.insp.merged(h.owner, readers[1])

	require.Eventually(t, func() bool { return h.executions(top)[0].Archived }, waitFor, time.Millisecond)
	h.sessions.mu.Lock()
	assert.ElementsMatch(t, append([]string{driver}, append(sessions, readers...)...), h.sessions.archived)
	h.sessions.mu.Unlock()
	h.colony.mu.Lock()
	assert.Equal(t, []string{driver + "-2"}, h.colony.released, "the site no session was given goes too")
	h.colony.mu.Unlock()
}

func TestTheSessionsOfAnExecutionStayWithoutTheSetting(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	_, err := h.runs.Start(t.Context(), h.owner, &hubloov1.StartExecutionRequest{TaskId: top, Mode: agents})
	require.NoError(t, err)
	driver := h.get(top).GetExecution().GetSessionId()
	h.hears(driver, "The user launched")
	one := h.does(driver, first)[0]
	h.records(top, "acme/api", 1)
	_, err = h.agents.Finish(t.Context(), h.owner, one)
	require.NoError(t, err)
	_, err = h.agents.MarkMerged(t.Context(), h.owner, driver, first, false)
	require.NoError(t, err)

	h.insp.merged(h.owner, driver)
	h.becomes(top, review)
	h.set(top, done)

	time.Sleep(20 * time.Millisecond)
	assert.False(t, h.executions(top)[0].Archived)
}

// pulls has the inspector show the pull request of the branch a session is on.
func (h *harness) pulls(sessionID string, number int32, state hubloov1.PullRequestState) {
	h.insp.mu.Lock()
	defer h.insp.mu.Unlock()
	h.insp.pulls[sessionID] = &hubloov1.PullRequest{Number: number, State: state}
}

func TestAPullRequestOpenedOnceAnotherMergedIsReviewed(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	h.create(top, "First", "")
	driver := h.launch(top, agents)
	merged, next := h.records(top, "acme/api", 1), h.records(top, "acme/api", 2)
	h.tasksChanged(top)
	require.Eventually(t, func() bool { return h.executions(top)[0].Review(next) != nil }, waitFor, time.Millisecond)

	// The merge is told once the orchestrator rests, on the branch of the next one already.
	h.pulls(driver, 2, hubloov1.PullRequestState_PULL_REQUEST_STATE_OPEN)
	h.insp.merged(h.owner, driver)

	assert.True(t, h.executions(top)[0].Review(merged).Merged)
	assert.False(t, h.executions(top)[0].Review(next).Merged)
}

func TestALaunchAfterAMergeNobodyToldStartsAnotherBranch(t *testing.T) {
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
	h.set(top, done)
	// The settings of its sessions do not archive them on merge.
	h.pulls(driver, 1, hubloov1.PullRequestState_PULL_REQUEST_STATE_MERGED)
	h.create(top, "Added", "")

	again := h.launch(top, agents)

	assert.True(t, h.executions(top)[0].Review(url).Merged)
	sess, err := h.repo.Get(t.Context(), h.owner, again)
	require.NoError(t, err)
	assert.Equal(t, "colony/"+again, sess.GetWorksite().GetBranch())
}

func TestAMessageThatCannotBeGivenIsGivenLater(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	one := h.does(driver, first)[0]
	h.sessions.mu.Lock()
	h.sessions.tellErr = errBoom
	h.sessions.mu.Unlock()

	_, err := h.agents.Finish(t.Context(), h.owner, one)
	require.NoError(t, err)

	require.Eventually(t, func() bool {
		h.sessions.mu.Lock()
		defer h.sessions.mu.Unlock()
		return h.sessions.tellErr == nil
	}, waitFor, time.Millisecond)
	// Any change of the user has what is left tried again before the delay.
	require.Eventually(t, func() bool {
		h.sessions.changed(h.owner, one)
		return h.heard(driver, "is finished") == 1
	}, waitFor, time.Millisecond)
}

func TestAMessageOfASessionThatIsGoneIsDropped(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	one := h.does(driver, first)[0]
	_, err := h.repo.Delete(t.Context(), h.owner, one)
	require.NoError(t, err)

	_, err = h.agents.Message(t.Context(), h.owner, driver, first, "Hello")

	refuses(t, err, "No agent answers")
	h.sessions.changed(h.owner, driver)
	h.hears(driver, "“First” ("+first+") was put back to do")
	assert.Equal(t, todo, h.get(first).GetStatus())
}

func TestDeletingTheChatThatDrivesAnExecutionStopsItsAgents(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	first := h.create(top, "First", "")
	driver := h.launch(top, agents)
	one := h.does(driver, first)[0]

	_, err := h.repo.Delete(t.Context(), h.owner, driver)
	require.NoError(t, err)
	h.tasksChanged(top)

	h.becomes(top, todo)
	h.becomes(first, todo)
	assert.Equal(t, ended, h.get(top).GetExecution().GetState())
	require.Eventually(t, func() bool {
		h.sessions.mu.Lock()
		defer h.sessions.mu.Unlock()
		return slices.Equal(h.sessions.interrupted, []string{one})
	}, waitFor, time.Millisecond, "nobody gathers what it does")
	h.does(h.launch(top, agents), first)
}

// tasksChanged tells the service that a task changed.
func (h *harness) tasksChanged(taskID string) {
	h.bus.Publish(h.owner, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: &hubloov1.Event{
		Change: &hubloov1.Event_TaskChanged{TaskChanged: &hubloov1.TaskChanged{TaskId: taskID}},
	}}})
}

func TestTheDatabaseFailing(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Task", "/work/api")
	h.create(top, "First", "")
	driver := h.launch(top, agents)
	h.stop()
	require.NoError(t, h.db.Close())
	ctx := t.Context()

	for name, call := range map[string]func() error{
		"start": func() error {
			_, err := h.runs.Start(ctx, h.owner, &hubloov1.StartExecutionRequest{TaskId: top, Mode: agents})
			return err
		},
		"pause":  func() error { _, err := h.runs.Pause(ctx, h.owner, top); return err },
		"resume": func() error { _, err := h.runs.ResumeExecution(ctx, h.owner, top); return err },
		"update": func() error {
			_, err := h.runs.UpdateTask(ctx, h.owner, &hubloov1.UpdateTaskRequest{TaskId: top, Status: todo.Enum()})
			return err
		},
		"block":   func() error { _, err := h.agents.Block(ctx, h.owner, driver, question); return err },
		"restart": func() error { return h.runs.Resume(ctx) },
		"place": func() error {
			_, _, err := h.sessions.folders.Place(ctx, h.owner, &hubloov1.Session{TaskId: top, TaskRole: orchestrator}, worksite.Request{})
			return err
		},
		"review site": func() error {
			_, _, err := h.sessions.folders.Place(ctx, h.owner, &hubloov1.Session{TaskId: top, TaskRole: reviewer}, worksite.Request{})
			return err
		},
		"additional": func() error {
			_, err := h.sessions.folders.Additional(ctx, h.owner, &hubloov1.Session{Id: driver, TaskRole: orchestrator})
			return err
		},
	} {
		require.ErrorContains(t, call(), "closed", name)
	}
	h.insp.merged(h.owner, driver)
}

func TestAStopThatWaitsTooLongSaysSo(t *testing.T) {
	h := setUp(t)
	hangs := &hangingSessions{fakeSessions: h.sessions, entered: make(chan struct{}), left: make(chan struct{})}
	engine := taskrunservice.NewEngine(h.store, h.bus)
	runs := taskrunservice.New(engine, h.tasks, hangs, &fakeInspector{}, worksite.NewSites(worksitefolder.New(), nil), usersqlite.New(h.db), zerolog.Nop())
	top := h.create("", "Task", "/work/api")
	h.create(top, "First", "")
	_, err := runs.Start(t.Context(), h.owner, &hubloov1.StartExecutionRequest{TaskId: top, Mode: agents})
	require.NoError(t, err)
	<-hangs.entered

	done, cancel := context.WithCancel(t.Context())
	cancel()
	require.ErrorIs(t, runs.Shutdown(done), context.Canceled)
	close(hangs.left)
	require.NoError(t, runs.Shutdown(t.Context()))
	assert.Equal(t, goes, h.get(top).GetExecution().GetState(), "the execution stays as it is")
}

// hangingSessions prepare no site before the test lets them.
type hangingSessions struct {
	*fakeSessions
	entered, left chan struct{}
}

func (f *hangingSessions) WaitPlaced(context.Context, string) error {
	close(f.entered)
	<-f.left
	return errBoom
}
