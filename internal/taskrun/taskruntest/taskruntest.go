// Package taskruntest is the contract every Repository of the executions of the tasks passes.
package taskruntest

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Repositories are the repositories the contract runs against, sharing one store.
type Repositories struct {
	Users      user.UserRepository
	Tasks      task.Repository
	Executions taskrun.Repository
}

const (
	goes  = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_RUNNING
	ended = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_ENDED
)

// fixture is an owner with a task and two sub-tasks, and a stranger.
type fixture struct {
	Repositories
	owner, stranger, space string
	it, first, second      *hubloov1.Task
}

func setUp(t *testing.T, open func(t *testing.T) Repositories) fixture {
	t.Helper()
	repos := open(t)
	owner, err := repos.Users.EnsureDefault(t.Context())
	require.NoError(t, err)
	stranger, err := repos.Users.Create(t.Context(), "stranger")
	require.NoError(t, err)
	space, err := repos.Tasks.CreateSpace(t.Context(), owner.ID, "Home")
	require.NoError(t, err)
	f := fixture{Repositories: repos, owner: owner.ID, stranger: stranger.ID, space: space.GetId()}
	f.it = f.create(t, "", "Share")
	f.first, f.second = f.create(t, f.it.GetId(), "Routes"), f.create(t, f.it.GetId(), "Screen")
	return f
}

func (f fixture) create(t *testing.T, parent, title string) *hubloov1.Task {
	t.Helper()
	made, err := f.Tasks.Create(t.Context(), f.owner, task.NewTask{SpaceID: f.space, ParentID: parent, Title: title})
	require.NoError(t, err)
	return made
}

// start creates an execution of a task, open.
func (f fixture) start(t *testing.T, taskID string) *taskrun.Execution {
	t.Helper()
	e := &taskrun.Execution{TaskID: taskID, Mode: hubloov1.TaskExecutionMode_TASK_EXECUTION_MODE_AGENTS, State: goes}
	require.NoError(t, f.Executions.Create(t.Context(), f.owner, e))
	return e
}

// full gives an execution of the fixture everything it may hold.
func (f fixture) full(e *taskrun.Execution) {
	e.SessionID, e.Briefed, e.Blocked = "ses_o", true, taskrun.CauseAsked
	e.Sites = []taskrun.Site{
		{Project: "github.com/acme/api", Folder: "/work/api", Worksite: worksite.Site{
			Provider: "colony", Name: "ses-o", Repository: "acme/api", Dir: "/envs/ses-o", Branch: "colony/ses-o",
		}},
		{Project: "/work/a", Folder: "/work/a", Worksite: worksite.Site{Dir: "/work/a"}},
	}
	e.Parts = []*taskrun.Part{
		{
			TaskID: f.second.GetId(), State: taskrun.PartStarted, SessionID: "ses_2", Note: "Mind the routes.", Told: taskrun.FactBlocked,
			Blocked: taskrun.CausePermission,
		},
		{TaskID: f.first.GetId(), State: taskrun.PartWaiting},
	}
	e.Reviews = []*taskrun.Review{
		{URL: "https://github.com/acme/web/pull/1", Repository: "acme/web", State: taskrun.ReviewApproved, SessionID: "ses_r", Merged: true},
		{URL: "https://github.com/acme/api/pull/2", Repository: "acme/api", SessionID: "ses_s", State: taskrun.ReviewAsked, Blocked: taskrun.CauseFailed},
	}
}

// Run runs the contract of the Repository against those open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()
	t.Run("executions", func(t *testing.T) { runExecutions(t, open) })
	t.Run("messages", func(t *testing.T) { runMessages(t, open) })
	t.Run("another user", func(t *testing.T) { runStranger(t, open) })
}

func runExecutions(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("keeps everything of an execution", func(t *testing.T) {
		f := setUp(t, open)
		e := f.start(t, f.it.GetId())
		assert.True(t, id.HasPrefix(e.ID, "exe"))
		assert.WithinDuration(t, time.Now(), e.CreateTime, time.Minute)

		f.full(e)
		require.NoError(t, f.Executions.Save(t.Context(), f.owner, e))
		require.NoError(t, f.Executions.Save(t.Context(), f.owner, e))

		got, err := f.Executions.OfTask(t.Context(), f.owner, f.it.GetId())
		require.NoError(t, err)
		assert.Equal(t, []*taskrun.Execution{e}, got)
	})

	t.Run("holds one execution of a task open at a time", func(t *testing.T) {
		f := setUp(t, open)
		first := f.start(t, f.it.GetId())

		require.ErrorIs(t, f.Executions.Create(t.Context(), f.owner, &taskrun.Execution{TaskID: f.it.GetId(), State: goes}), taskrun.ErrRunning)
		require.ErrorIs(t, f.Executions.Create(t.Context(), f.owner, &taskrun.Execution{TaskID: "tsk_1", State: goes}), task.ErrNotFound)

		first.State = ended
		require.NoError(t, f.Executions.Save(t.Context(), f.owner, first))
		second := f.start(t, f.it.GetId())
		got, err := f.Executions.OfTask(t.Context(), f.owner, f.it.GetId())
		require.NoError(t, err)
		require.Len(t, got, 2)
		assert.Equal(t, second.ID, got[0].ID, "the latest comes first")
	})

	t.Run("finds the execution of a session", func(t *testing.T) {
		f := setUp(t, open)
		earlier := f.start(t, f.it.GetId())
		f.full(earlier)
		earlier.State = ended
		require.NoError(t, f.Executions.Save(t.Context(), f.owner, earlier))
		later := f.start(t, f.it.GetId())
		later.SessionID = "ses_r"
		require.NoError(t, f.Executions.Save(t.Context(), f.owner, later))

		for sessionID, want := range map[string]string{"ses_o": earlier.ID, "ses_2": earlier.ID, "ses_r": later.ID} {
			got, err := f.Executions.OfSession(t.Context(), f.owner, sessionID)
			require.NoError(t, err, sessionID)
			assert.Equal(t, want, got.ID, sessionID)
		}
		for _, sessionID := range []string{"ses_none", ""} {
			_, err := f.Executions.OfSession(t.Context(), f.owner, sessionID)
			require.ErrorIs(t, err, taskrun.ErrNotFound)
		}
	})

	t.Run("lists those open, and those of a done task to archive", func(t *testing.T) {
		f := setUp(t, open)
		first, second := f.start(t, f.it.GetId()), f.start(t, f.first.GetId())
		ids := func(list []*taskrun.Execution, err error) []string {
			t.Helper()
			require.NoError(t, err)
			got := []string{}
			for _, e := range list {
				got = append(got, e.ID)
			}
			return got
		}
		assert.Equal(t, []string{first.ID, second.ID}, ids(f.Executions.Open(t.Context(), f.owner)))

		first.State = ended
		require.NoError(t, f.Executions.Save(t.Context(), f.owner, first))
		assert.Equal(t, []string{second.ID}, ids(f.Executions.Open(t.Context(), f.owner)))
		assert.Empty(t, ids(f.Executions.Unarchived(t.Context(), f.owner)), "its task is not done")
		f.it.Status = hubloov1.TaskStatus_TASK_STATUS_DONE
		_, err := f.Tasks.Update(t.Context(), f.owner, f.it)
		require.NoError(t, err)
		assert.Equal(t, []string{first.ID}, ids(f.Executions.Unarchived(t.Context(), f.owner)))
		first.Archived = true
		require.NoError(t, f.Executions.Save(t.Context(), f.owner, first))
		assert.Empty(t, ids(f.Executions.Unarchived(t.Context(), f.owner)))
	})

	t.Run("shows the latest of each task of a space", func(t *testing.T) {
		f := setUp(t, open)
		first := f.start(t, f.it.GetId())
		first.State = ended
		require.NoError(t, f.Executions.Save(t.Context(), f.owner, first))
		second := f.start(t, f.it.GetId())
		second.SessionID = "ses_o"
		require.NoError(t, f.Executions.Save(t.Context(), f.owner, second))

		latest, err := f.Executions.Latest(t.Context(), f.owner, f.space)

		require.NoError(t, err)
		require.Len(t, latest, 1)
		shown := latest[f.it.GetId()]
		assert.Equal(t, goes, shown.GetState())
		assert.Equal(t, hubloov1.TaskExecutionMode_TASK_EXECUTION_MODE_AGENTS, shown.GetMode())
		assert.Equal(t, "ses_o", shown.GetSessionId())
		elsewhere, err := f.Executions.Latest(t.Context(), f.owner, "spc_other")
		require.NoError(t, err)
		assert.Empty(t, elsewhere)
	})

	t.Run("goes with its task, and its parts with their sub-tasks", func(t *testing.T) {
		f := setUp(t, open)
		e := f.start(t, f.it.GetId())
		f.full(e)
		require.NoError(t, f.Executions.Save(t.Context(), f.owner, e))

		require.NoError(t, f.Tasks.Delete(t.Context(), f.owner, f.second.GetId()))
		require.NoError(t, f.Executions.Save(t.Context(), f.owner, e), "a part whose sub-task is gone is left out")
		got, err := f.Executions.OfTask(t.Context(), f.owner, f.it.GetId())
		require.NoError(t, err)
		require.Len(t, got[0].Parts, 1)
		assert.Equal(t, f.first.GetId(), got[0].Parts[0].TaskID)

		require.NoError(t, f.Tasks.Delete(t.Context(), f.owner, f.it.GetId()))
		require.ErrorIs(t, f.Executions.Save(t.Context(), f.owner, e), taskrun.ErrNotFound)
	})

	t.Run("deletes an execution", func(t *testing.T) {
		f := setUp(t, open)
		e := f.start(t, f.it.GetId())

		require.NoError(t, f.Executions.Delete(t.Context(), f.owner, e.ID))

		require.ErrorIs(t, f.Executions.Delete(t.Context(), f.owner, e.ID), taskrun.ErrNotFound)
		got, err := f.Executions.OfTask(t.Context(), f.owner, f.it.GetId())
		require.NoError(t, err)
		assert.Empty(t, got)
	})
}

func runMessages(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("keeps the messages until they are delivered, and after", func(t *testing.T) {
		f := setUp(t, open)
		first := taskrun.Message{TaskID: f.it.GetId(), To: "ses_o", Text: "Ready", Waits: true}
		second := taskrun.Message{TaskID: f.it.GetId(), From: "ses_2", FromName: "Screen", To: "ses_o", Text: "Which route?"}
		require.NoError(t, f.Executions.AddMessage(t.Context(), f.owner, &first))
		require.NoError(t, f.Executions.AddMessage(t.Context(), f.owner, &second))
		assert.True(t, id.HasPrefix(first.ID, "msg"))
		assert.WithinDuration(t, time.Now(), first.CreateTime, time.Minute)

		got, err := f.Executions.Undelivered(t.Context(), f.owner)
		require.NoError(t, err)
		assert.Equal(t, []taskrun.Message{first, second}, got)

		first.Waits, first.Delivered = false, true
		require.NoError(t, f.Executions.SaveMessage(t.Context(), f.owner, first))
		got, err = f.Executions.Undelivered(t.Context(), f.owner)
		require.NoError(t, err)
		assert.Equal(t, []taskrun.Message{second}, got)
		got, err = f.Executions.Messages(t.Context(), f.owner, f.it.GetId())
		require.NoError(t, err)
		assert.Equal(t, []taskrun.Message{first, second}, got)

		require.NoError(t, f.Executions.DropMessage(t.Context(), f.owner, first.ID))
		require.NoError(t, f.Executions.DropMessage(t.Context(), f.owner, first.ID))
		got, err = f.Executions.Messages(t.Context(), f.owner, f.it.GetId())
		require.NoError(t, err)
		assert.Equal(t, []taskrun.Message{second}, got)
	})

	t.Run("go with their task", func(t *testing.T) {
		f := setUp(t, open)
		m := taskrun.Message{TaskID: f.it.GetId(), To: "ses_o", Text: "Ready"}
		require.NoError(t, f.Executions.AddMessage(t.Context(), f.owner, &m))

		require.NoError(t, f.Tasks.Delete(t.Context(), f.owner, f.it.GetId()))

		got, err := f.Executions.Undelivered(t.Context(), f.owner)
		require.NoError(t, err)
		assert.Empty(t, got)
		require.NoError(t, f.Executions.SaveMessage(t.Context(), f.owner, m), "a message that is gone is no error")
		require.ErrorIs(t, f.Executions.AddMessage(t.Context(), f.owner, &m), task.ErrNotFound)
	})
}

func runStranger(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()
	f := setUp(t, open)
	e := f.start(t, f.it.GetId())
	f.full(e)
	require.NoError(t, f.Executions.Save(t.Context(), f.owner, e))
	m := taskrun.Message{TaskID: f.it.GetId(), To: "ses_o", Text: "Ready"}
	require.NoError(t, f.Executions.AddMessage(t.Context(), f.owner, &m))
	ctx := t.Context()

	require.ErrorIs(t, f.Executions.Create(ctx, f.stranger, &taskrun.Execution{TaskID: f.first.GetId(), State: goes}), task.ErrNotFound)
	require.ErrorIs(t, f.Executions.Save(ctx, f.stranger, e), taskrun.ErrNotFound)
	require.ErrorIs(t, f.Executions.Delete(ctx, f.stranger, e.ID), taskrun.ErrNotFound)
	require.ErrorIs(t, f.Executions.AddMessage(ctx, f.stranger, &taskrun.Message{TaskID: f.it.GetId()}), task.ErrNotFound)
	_, err := f.Executions.OfSession(ctx, f.stranger, "ses_o")
	require.ErrorIs(t, err, taskrun.ErrNotFound)
	for name, list := range map[string]func() (int, error){
		"of the task": func() (int, error) {
			got, err := f.Executions.OfTask(ctx, f.stranger, f.it.GetId())
			return len(got), err
		},
		"open":       func() (int, error) { got, err := f.Executions.Open(ctx, f.stranger); return len(got), err },
		"unarchived": func() (int, error) { got, err := f.Executions.Unarchived(ctx, f.stranger); return len(got), err },
		"latest":     func() (int, error) { got, err := f.Executions.Latest(ctx, f.stranger, f.space); return len(got), err },
		"messages": func() (int, error) {
			got, err := f.Executions.Messages(ctx, f.stranger, f.it.GetId())
			return len(got), err
		},
		"undelivered": func() (int, error) { got, err := f.Executions.Undelivered(ctx, f.stranger); return len(got), err },
	} {
		count, err := list()
		require.NoError(t, err, name)
		assert.Zero(t, count, name)
	}
	m.Delivered = true
	require.NoError(t, f.Executions.SaveMessage(ctx, f.stranger, m))
	require.NoError(t, f.Executions.DropMessage(ctx, f.stranger, m.ID))
	left, err := f.Executions.Undelivered(ctx, f.owner)
	require.NoError(t, err)
	assert.Len(t, left, 1, "a stranger changes nothing")
}
