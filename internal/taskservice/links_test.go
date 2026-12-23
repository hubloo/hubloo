package taskservice_test

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskservice"
)

const (
	chat         = hubloov1.TaskRole_TASK_ROLE_CHAT
	panel        = hubloov1.TaskRole_TASK_ROLE_PANEL
	orchestrator = hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR
	worker       = hubloov1.TaskRole_TASK_ROLE_WORKER
	reviewer     = hubloov1.TaskRole_TASK_ROLE_REVIEWER
)

// session stores a session of a task, created minutes after the epoch.
func (h *harness) session(taskID string, role hubloov1.TaskRole, minutes int) string {
	h.t.Helper()
	s := &hubloov1.Session{
		Cwd: "/work/api", TaskId: taskID, TaskRole: role, CreateTime: timestamppb.New(time.Unix(0, 0).Add(time.Duration(minutes) * time.Minute)),
	}
	require.NoError(h.t, sessionsqlite.New(h.db).Create(h.t.Context(), h.user, s))
	return s.GetId()
}

// told runs a call of the links in a unit of work, and returns the tasks its events name.
func (h *harness) told(
	call func(ctx context.Context, tx store.Tx, userID, taskID string) ([]*hubloov1.Event, error), userID, taskID string,
) ([]string, error) {
	h.t.Helper()
	var changed []string
	err := h.store.WithTx(h.t.Context(), func(ctx context.Context, tx store.Tx) error {
		events, err := call(ctx, tx, userID, taskID)
		for _, e := range events {
			changed = append(changed, e.GetTaskChanged().GetTaskId())
		}
		return err
	})
	return changed, err
}

// titled returns the title the links give of a task.
func (h *harness) titled(userID, taskID string) (title string, err error) {
	h.t.Helper()
	err = h.store.WithTx(h.t.Context(), func(ctx context.Context, tx store.Tx) error {
		title, err = taskservice.NewLinks().Title(ctx, tx, userID, taskID)
		return err
	})
	return title, err
}

// answered tells the links that the user wrote in a chat no execution opened.
func answered(ctx context.Context, tx store.Tx, userID, taskID string) ([]*hubloov1.Event, error) {
	return taskservice.NewLinks().Answered(ctx, tx, userID, "ses_chat", taskID)
}

func TestATaskShowsItsLatestChat(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride")
	sub := h.create(top, "Dev")
	assert.Empty(t, h.page(top).GetTask().GetSessionId())

	h.session(top, chat, 1)
	latest := h.session(top, orchestrator, 3)
	h.session(top, chat, 2)
	h.session(top, panel, 4)
	h.session(top, reviewer, 5)
	done := h.session(sub, worker, 6)

	assert.Equal(t, latest, h.page(top).GetTask().GetSessionId())
	listed, err := h.ListTasks(t.Context(), h.user, h.space)
	require.NoError(t, err)
	tree := task.NewTree(listed)
	assert.Equal(t, latest, tree.Task(top).GetSessionId())
	assert.Equal(t, done, tree.Task(sub).GetSessionId())
	updated, err := h.UpdateTask(t.Context(), h.user, &hubloov1.UpdateTaskRequest{TaskId: top})
	require.NoError(t, err)
	assert.Equal(t, latest, updated.GetSessionId())
}

func TestATaskIsToldOfItsChats(t *testing.T) {
	h := setUp(t)
	it := h.create("", "Task")
	links := taskservice.NewLinks()

	changed, err := h.told(links.Linked, h.user, it)
	require.NoError(t, err)
	assert.Equal(t, []string{it}, changed)

	for name, c := range map[string]struct{ user, task string }{"gone": {h.user, "tsk_gone"}, "of another": {"usr_other", it}} {
		_, err = h.told(links.Linked, c.user, c.task)
		require.ErrorIs(t, err, task.ErrNotFound, name)
		_, err = h.told(answered, c.user, c.task)
		require.ErrorIs(t, err, task.ErrNotFound, name)
		_, err = h.titled(c.user, c.task)
		require.ErrorIs(t, err, task.ErrNotFound, name)
	}
	title, err := h.titled(h.user, it)
	require.NoError(t, err)
	assert.Equal(t, "Task", title)
}

func TestAnAnswerPutsABlockedTaskBackToRunning(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride")
	dev, design := h.create(top, "Dev"), h.create(top, "Design")
	h.set(dev, blocked)
	require.Equal(t, blocked, h.status(top))

	changed, err := h.told(answered, h.user, top)
	require.NoError(t, err)
	assert.Empty(t, changed)
	assert.Equal(t, blocked, h.status(top), "the question is in the chat of the sub-task")

	changed, err = h.told(answered, h.user, dev)
	require.NoError(t, err)
	assert.Equal(t, []string{dev}, changed)
	assert.Equal(t, running, h.status(dev))
	assert.Equal(t, running, h.status(top), "the tasks above follow")

	for _, status := range []hubloov1.TaskStatus{todo, running, review, done} {
		h.set(design, status)
		changed, err = h.told(answered, h.user, design)
		require.NoError(t, err)
		assert.Empty(t, changed)
		assert.Equal(t, status, h.status(design), "a message alone changes nothing else")
	}
}

func TestTheChatsOutliveTheirTasks(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride")
	dev := h.create(top, "Dev")
	model := h.create(dev, "Model")
	other := h.create("", "Other")
	h.changes()
	h.chats.sessions = []string{"ses_1", "ses_2"}

	require.NoError(t, h.DeleteTask(t.Context(), h.user, dev))

	assert.ElementsMatch(t, []string{dev, model}, h.chats.unlinked, "the tasks under it go too")
	assert.Equal(t, []string{"ses_1", "ses_2"}, h.chats.stopped)
	var told []string
	for range 3 {
		e := (<-h.events.Frames()).GetEvent()
		told = append(told, e.GetSession().GetId()+e.GetTaskChanged().GetTaskId())
	}
	assert.Equal(t, []string{"ses_1", "ses_2", dev}, told)

	h.chats.unlinked, h.chats.stopped = nil, nil
	require.NoError(t, h.DeleteSpace(t.Context(), h.user, h.space))
	assert.ElementsMatch(t, []string{top, other}, h.chats.unlinked)
	assert.Equal(t, []string{"ses_1", "ses_2"}, h.chats.stopped)
}

func TestATaskWhoseChatsCannotLeaveStays(t *testing.T) {
	h := setUp(t)
	it := h.create("", "Task")
	h.upload(it, "a.txt", "a", "")
	h.chats.err = errors.New("busy")

	require.ErrorContains(t, h.DeleteTask(t.Context(), h.user, it), "busy")
	require.ErrorContains(t, h.DeleteSpace(t.Context(), h.user, h.space), "busy")

	assert.Equal(t, "Task", h.page(it).GetTask().GetTitle())
	assert.Len(t, h.files(), 1)
	assert.Empty(t, h.chats.stopped)
}
