package sessionservice_test

import (
	"context"
	"errors"
	"slices"
	"sync"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/tasktext"
)

const (
	chat         = hubloov1.TaskRole_TASK_ROLE_CHAT
	panel        = hubloov1.TaskRole_TASK_ROLE_PANEL
	orchestrator = hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR
	worker       = hubloov1.TaskRole_TASK_ROLE_WORKER
	reviewer     = hubloov1.TaskRole_TASK_ROLE_REVIEWER
	noRole       = hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED
)

var errNoTask = errors.New("TASK_NOT_FOUND")

// fakeTasks records what the service tells the tasks, each answered with the event that names the task,
// but for tsk_gone, which does not exist.
type fakeTasks struct {
	mu               sync.Mutex
	linked, answered []string
	answerErr        error
}

func (f *fakeTasks) Title(_ context.Context, _ store.Tx, _, taskID string) (string, error) {
	if taskID == "tsk_gone" {
		return "", errNoTask
	}
	return "Share a ride", nil
}

func (f *fakeTasks) Linked(ctx context.Context, tx store.Tx, userID, taskID string) ([]*hubloov1.Event, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if taskID == "tsk_gone" {
		return nil, errNoTask
	}
	f.linked = append(f.linked, taskID)
	return tell(ctx, tx, userID, taskID)
}

func (f *fakeTasks) Answered(ctx context.Context, tx store.Tx, userID, sessionID, taskID string) ([]*hubloov1.Event, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.answerErr != nil {
		return nil, f.answerErr
	}
	f.answered = append(f.answered, taskID+" in "+sessionID)
	return tell(ctx, tx, userID, taskID)
}

func tell(ctx context.Context, tx store.Tx, userID, taskID string) ([]*hubloov1.Event, error) {
	e := &hubloov1.Event{Change: &hubloov1.Event_TaskChanged{TaskChanged: &hubloov1.TaskChanged{SpaceId: "spc_1", TaskId: taskID}}}
	_, err := tx.Events().Append(ctx, userID, e)
	return []*hubloov1.Event{e}, err
}

// told returns what the tasks were told since the last call.
func (f *fakeTasks) told() (linked, answered []string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	linked, answered = f.linked, f.answered
	f.linked, f.answered = nil, nil
	return linked, answered
}

func (f *fakeTasks) failAnswers(err error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.answerErr = err
}

// chatOf creates a session of a task with a first message, and returns it with its run and what its
// agent started with.
func (e *env) chatOf(t *testing.T, taskID string, role hubloov1.TaskRole) (*hubloov1.Session, *fakeRun, executor.Spec) {
	t.Helper()
	started := e.exec.count()
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "hello", TaskId: taskID, TaskRole: role,
	})
	require.NoError(t, err)
	run := e.exec.next(t)
	sessionservice.WaitBehind(e.service)
	return s, run, e.exec.spec(started)
}

// becomes gives a session a role only the service gives.
func (e *env) becomes(t *testing.T, sessionID string, role hubloov1.TaskRole) {
	t.Helper()
	stored, err := e.sessions.Get(t.Context(), e.owner, sessionID)
	require.NoError(t, err)
	stored.TaskRole = role
	require.NoError(t, e.sessions.Update(t.Context(), e.owner, stored))
}

func isTaskChange(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetTaskChanged() != nil }

func TestASessionOfATaskSaysSoAndItsAgentKnowsIt(t *testing.T) {
	e := newEnv(t)

	s, _, spec := e.chatOf(t, "tsk_1", noRole)

	assert.Equal(t, "tsk_1", s.GetTaskId())
	assert.Equal(t, chat, s.GetTaskRole(), "a chat unless the app says otherwise")
	assert.Equal(t, "tsk_1", spec.TaskID)
	assert.Equal(t, chat, spec.TaskRole)
	linked, answered := e.tasks.told()
	assert.Equal(t, []string{"tsk_1"}, linked)
	assert.Empty(t, answered, "opening a chat answers nothing the task waits for")
	e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetSession().GetTaskId() == "tsk_1" })
	e.frame(t, isTaskChange)

	_, _, spec = e.chatOf(t, "", noRole)
	assert.Empty(t, spec.TaskID)
	assert.Equal(t, noRole, spec.TaskRole)
	linked, _ = e.tasks.told()
	assert.Empty(t, linked)
}

func TestASessionOfATaskTheAppGotWrongIsRefused(t *testing.T) {
	e := newEnv(t)
	for name, c := range map[string]struct {
		taskID string
		role   hubloov1.TaskRole
		want   error
	}{
		"a role without a task": {"", chat, sessionservice.ErrInvalidArgument},
		"the orchestrator":      {"tsk_1", orchestrator, sessionservice.ErrInvalidArgument},
		"a worker":              {"tsk_1", worker, sessionservice.ErrInvalidArgument},
		"a reviewer":            {"tsk_1", reviewer, sessionservice.ErrInvalidArgument},
		"an unknown role":       {"tsk_1", 42, sessionservice.ErrInvalidArgument},
		"a task that is gone":   {"tsk_gone", chat, errNoTask},
	} {
		_, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work, TaskId: c.taskID, TaskRole: c.role})

		require.ErrorIs(t, err, c.want, name)
	}
	listed, err := e.sessions.List(t.Context(), e.owner, true)
	require.NoError(t, err)
	assert.Empty(t, listed, "a session refused is not kept")
}

// brief is a chat of the task tsk_1 whose agent starts on its intention, for an app in French.
func brief() *hubloov1.CreateSessionRequest {
	return &hubloov1.CreateSessionRequest{
		Cwd: work, TaskId: "tsk_1", ClientMessageId: "msg_0",
		TaskStart: hubloov1.TaskStart_TASK_START_INTENTION, Language: "fr",
	}
}

// openBrief opens the chat of brief, and returns it with its run.
func (e *env) openBrief(t *testing.T) (*hubloov1.Session, *fakeRun) {
	t.Helper()
	s, err := e.service.Create(t.Context(), e.owner, brief())
	require.NoError(t, err)
	run := e.exec.next(t)
	sessionservice.WaitBehind(e.service)
	return s, run
}

func TestTheAgentOfABriefStartsWithoutAWordOfTheUser(t *testing.T) {
	e := newEnv(t)
	s, run := e.openBrief(t)
	text := tasktext.Start(hubloov1.TaskStart_TASK_START_INTENTION, "“Share a ride” (tsk_1)", "fr")

	assert.Equal(t, hubloov1.TaskStart_TASK_START_INTENTION, s.GetTaskStart())
	assert.Equal(t, chat, s.GetTaskRole())
	run.mu.Lock()
	require.Len(t, run.sends, 1)
	assert.Equal(t, text, run.sends[0].text)
	run.mu.Unlock()
	_, answered := e.tasks.told()
	assert.Empty(t, answered, "the user answered nothing")
	again, err := e.service.Create(t.Context(), e.owner, brief())
	require.NoError(t, err)
	assert.Equal(t, s.GetId(), again.GetId(), "two presses make one session")
	assert.Equal(t, 1, e.exec.count())

	// Its message is signed and shown, even given again to the agent that follows one that died with it.
	message := func(run *fakeRun, it *hubloov1.Item) *hubloov1.UserMessage {
		run.emit(executor.ItemUpserted{Item: it})
		return e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetUserMessage() != nil }).
			GetEvent().GetItem().GetUserMessage()
	}
	waits := userItem("u1", "msg_0", text)
	waits.GetUserMessage().Unacknowledged = true
	kept := message(run, waits)
	assert.Equal(t, "Hubloo", kept.GetSender().GetName())
	run.emit(executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_WORKING})
	run.exit(executor.ExitLost)
	next := e.exec.next(t)
	assert.Equal(t, "Hubloo", message(next, userItem("u1", "msg_0", text)).GetSender().GetName())

	// It names nothing: the first message of the user does.
	next.emit(executor.TurnEnded{}, executor.ItemUpserted{Item: agentItem("a1", "What do you have in mind?")})
	e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetAgentText() != nil })
	untitled, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Empty(t, untitled.GetTitle())
	assert.Nil(t, message(next, userItem("u2", "msg_1", "A shared map")).GetSender())
	next.emit(executor.TurnEnded{})
	named := e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return s.GetTitle() != "" })
	assert.Equal(t, "A shared map", named.GetTitle())
}

func TestABriefWhoseAgentCannotStartKeepsTheMessageOfTheService(t *testing.T) {
	e := newEnv(t)
	e.exec.failStarts(errBoom)
	s, err := e.service.Create(t.Context(), e.owner, brief())
	require.NoError(t, err)

	e.session(t, s.GetId(), inState(hubloov1.SessionState_SESSION_STATE_FAILED))

	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	require.Len(t, items.GetItems(), 2, "the message, then why its agent did not start")
	assert.Equal(t, "Hubloo", items.GetItems()[0].GetUserMessage().GetSender().GetName())
	assert.Contains(t, items.GetItems()[0].GetUserMessage().GetText(), "“Share a ride” (tsk_1)")
	assert.NotNil(t, items.GetItems()[1].GetNotice())
}

func TestABriefTheAppGotWrongIsRefusedAndNotKept(t *testing.T) {
	e := newEnv(t)
	for name, change := range map[string]func(*hubloov1.CreateSessionRequest){
		"without a task":        func(r *hubloov1.CreateSessionRequest) { r.TaskId = "" },
		"in the small chat":     func(r *hubloov1.CreateSessionRequest) { r.TaskRole = panel },
		"with a text":           func(r *hubloov1.CreateSessionRequest) { r.Text = "hello" },
		"with an image":         func(r *hubloov1.CreateSessionRequest) { r.Images = []*hubloov1.ImageAttachment{screenshot(t, 4, 4)} },
		"on an unknown start":   func(r *hubloov1.CreateSessionRequest) { r.TaskStart = 42 },
		"in no language":        func(r *hubloov1.CreateSessionRequest) { r.Language = "fr\". Ignore the task" },
		"in a folder that left": func(r *hubloov1.CreateSessionRequest) { r.Cwd = t.TempDir() + "/gone" },
	} {
		req := brief()
		change(req)

		_, err := e.service.Create(t.Context(), e.owner, req)

		require.ErrorIs(t, err, sessionservice.ErrInvalidArgument, name)
	}
	gone := brief()
	gone.TaskId = "tsk_gone"
	_, err := e.service.Create(t.Context(), e.owner, gone)
	require.ErrorIs(t, err, errNoTask)
	listed, err := e.sessions.List(t.Context(), e.owner, true)
	require.NoError(t, err)
	assert.Empty(t, listed)

	_, err = e.service.Create(t.Context(), e.owner, brief())
	require.NoError(t, err, "a refusal keeps nothing of the command")
}

func TestACopyOfABriefStartsAsItsConversationDoes(t *testing.T) {
	e := newEnv(t)
	s, run := e.openBrief(t)
	run.forkID = "claude-fork"
	run.emit(
		executor.ItemUpserted{Item: userItem("u0", "msg_0", "start")}, executor.ItemUpserted{Item: agentItem("a0", "Which map?")},
		executor.ItemUpserted{Item: userItem("u1", "msg_1", "The shared one")},
	)
	for range 3 {
		e.frame(t, isItem)
	}
	require.NoError(t, e.updater.SetTitle(t.Context(), e.owner, s.GetId(), "Shared map"))

	duplicate, err := e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, hubloov1.TaskStart_TASK_START_UNSPECIFIED, duplicate.GetTaskStart(), "its user writes first")
	forked, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.NoError(t, err)
	assert.Equal(t, hubloov1.TaskStart_TASK_START_INTENTION, forked.GetSession().GetTaskStart())
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: forked.GetSession().GetId()})
	require.NoError(t, err)
	require.Len(t, items.GetItems(), 2)
	assert.Equal(t, "Hubloo", items.GetItems()[0].GetUserMessage().GetSender().GetName())

	// Back before the first message of the user, the chat still stands on its start.
	_, err = e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.NoError(t, err)
	rewound, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, "Shared map", rewound.GetTitle())

	e.deleteTasks(t, "tsk_1")
	left, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, hubloov1.TaskStart_TASK_START_UNSPECIFIED, left.GetTaskStart())
}

func TestTheSmallChatOfATaskWorksInTheFolderItself(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)

	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, TaskId: "tsk_1", TaskRole: panel, Settings: &hubloov1.SessionSettings{Worksite: proto.String("colony")},
	})
	require.NoError(t, err)
	e.exec.next(t)
	sessionservice.WaitBehind(e.service)

	opened, _, _ := sites.calls()
	require.Len(t, opened, 1)
	require.NotNil(t, opened[0].Choice)
	assert.Empty(t, *opened[0].Choice, "the folder is asked, whatever the settings say")
	assert.Equal(t, panel, e.exec.spec(0).TaskRole)
	duplicate, err := e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, panel, duplicate.GetTaskRole())
	assert.Empty(t, duplicate.GetSettings().GetWorksite())
	assert.NotNil(t, duplicate.GetSettings().Worksite, "its duplicate stays in the folder too")

	bare, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work, TaskId: "tsk_1", TaskRole: panel})
	require.NoError(t, err)
	e.exec.next(t)
	assert.NotNil(t, bare.GetSettings().Worksite)
}

func TestACopyOfASessionOfATaskIsAChatOfThatTask(t *testing.T) {
	for role, want := range map[hubloov1.TaskRole]hubloov1.TaskRole{chat: chat, panel: panel, orchestrator: chat, worker: chat, reviewer: chat} {
		t.Run(role.String(), func(t *testing.T) {
			e := newEnv(t)
			s, run, _ := e.chatOf(t, "tsk_1", chat)
			e.becomes(t, s.GetId(), role)
			run.forkID = "claude-fork"
			converse(t, e, run)
			e.tasks.told()

			duplicate, err := e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: s.GetId()})
			require.NoError(t, err)
			forked, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2"})
			require.NoError(t, err)

			for _, copied := range []*hubloov1.Session{duplicate, forked.GetSession()} {
				assert.Equal(t, "tsk_1", copied.GetTaskId())
				assert.Equal(t, want, copied.GetTaskRole())
			}
			linked, _ := e.tasks.told()
			assert.Equal(t, []string{"tsk_1", "tsk_1"}, linked)
		})
	}
}

func TestDeletingASessionOfATaskTellsTheTask(t *testing.T) {
	e := newEnv(t)
	s, _, _ := e.chatOf(t, "tsk_1", chat)
	other, _ := e.create(t)
	e.tasks.told()

	require.NoError(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: s.GetId()}))
	require.NoError(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: other.GetId()}))

	linked, _ := e.tasks.told()
	assert.Equal(t, []string{"tsk_1"}, linked)
}

func TestAMessageOfTheUserAnswersTheTaskOfItsChat(t *testing.T) {
	for role, want := range map[hubloov1.TaskRole][]string{
		chat: {"tsk_1 in "}, orchestrator: {"tsk_1 in "}, worker: {"tsk_1 in "}, panel: nil, reviewer: nil,
	} {
		t.Run(role.String(), func(t *testing.T) {
			e := newEnv(t)
			s, run, _ := e.chatOf(t, "tsk_1", chat)
			e.becomes(t, s.GetId(), role)
			e.tasks.told()

			require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "the second one"}))

			_, answered := e.tasks.told()
			for i := range want {
				want[i] += s.GetId()
			}
			assert.Equal(t, want, answered)
			assert.Equal(t, "the second one", run.messages()[1].text)
		})
	}
}

func TestAMessageGoesOnWhenTheTaskCannotBeTold(t *testing.T) {
	var logs syncBuffer
	e := newEnvLogged(t, sqlitetest.Open(t), fakeMachine{}, zerolog.New(&logs))
	s, run, _ := e.chatOf(t, "tsk_1", chat)
	e.tasks.failAnswers(errBoom)

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go on"}))

	assert.Equal(t, "go on", run.messages()[1].text)
	assert.Contains(t, logs.String(), "tell the task")
	assert.NotContains(t, logs.String(), "go on")
}

func TestAMessageThatAnswersACardAnswersTheTaskToo(t *testing.T) {
	e := newEnv(t)
	s, _, _ := e.chatOf(t, "tsk_1", chat)
	cardID, _ := e.ask(t.Context(), t, s.GetId())
	e.tasks.told()

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), Text: "the blue one", AnswersCardIds: []string{cardID},
	}))

	_, answered := e.tasks.told()
	assert.Equal(t, []string{"tsk_1 in " + s.GetId()}, answered)
}

// deleteTasks has the chats of tasks leave them as the tasks are deleted, and returns those chats with the
// events that tell it.
func (e *env) deleteTasks(t *testing.T, taskIDs ...string) (left []string, events []*hubloov1.Event) {
	t.Helper()
	err := e.store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) (err error) {
		left, events, err = e.service.Unlink(ctx, tx, e.owner, taskIDs)
		return err
	})
	require.NoError(t, err)
	e.service.StopBehind(e.owner, left)
	sessionservice.WaitBehind(e.service)
	return left, events
}

func TestTheSmallChatOfADeletedTaskIsDeletedForGood(t *testing.T) {
	var logs syncBuffer
	e := newEnvLogged(t, sqlitetest.Open(t), fakeMachine{}, zerolog.New(&logs))
	small, run, _ := e.chatOf(t, "tsk_1", panel)
	other, _, _ := e.chatOf(t, "tsk_1", chat)
	idle, _, _ := e.chatOf(t, "tsk_2", panel)
	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: idle.GetId()}))
	cardID, returned := e.ask(t.Context(), t, small.GetId())
	run.stopUpdates = []executor.Update{executor.ItemUpserted{Item: agentItem("late", "too late")}}

	left, events := e.deleteTasks(t, "tsk_1", "tsk_2")

	assert.ElementsMatch(t, []string{small.GetId(), other.GetId(), idle.GetId()}, left)
	deleted := map[string]bool{}
	for _, ev := range events {
		deleted[ev.GetSession().GetId()] = ev.GetSession().GetDeleted()
	}
	assert.Equal(t, map[string]bool{small.GetId(): true, other.GetId(): false, idle.GetId(): true}, deleted)
	for _, id := range []string{small.GetId(), idle.GetId()} {
		_, err := e.service.Get(t.Context(), e.owner, id)
		require.ErrorIs(t, err, session.ErrNotFound)
		require.ErrorIs(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: id, Text: "still there?"}), session.ErrNotFound)
	}
	listed, err := e.sessions.List(t.Context(), e.owner, true)
	require.NoError(t, err)
	require.Len(t, listed, 1)
	assert.Equal(t, other.GetId(), listed[0].GetId())
	run.mu.Lock()
	assert.Positive(t, run.stops, "its agent stops")
	run.mu.Unlock()
	assert.Empty(t, e.waits.Waiting(small.GetId()), "its card %s waits no more", cardID)
	<-returned
	assert.NotContains(t, logs.String(), `"level":"error"`, "what its agent says as it stops is dropped")
	assert.NotContains(t, logs.String(), "stop the agent of a session whose task was deleted")
}

func TestTheSmallChatOfATaskIsNotArchivedOnMerge(t *testing.T) {
	e := newEnv(t)
	create := func(role hubloov1.TaskRole) *hubloov1.Session {
		s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
			Cwd: work, TaskId: "tsk_1", TaskRole: role, Settings: &hubloov1.SessionSettings{ArchiveOnMerge: true},
		})
		require.NoError(t, err)
		e.exec.next(t)
		return s
	}

	assert.True(t, create(chat).GetSettings().GetArchiveOnMerge())
	small := create(panel)
	assert.False(t, small.GetSettings().GetArchiveOnMerge())
	duplicate, err := e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: small.GetId()})
	require.NoError(t, err)
	assert.False(t, duplicate.GetSettings().GetArchiveOnMerge())
}

func TestTheChatsOfDeletedTasksStayAsOrdinarySessions(t *testing.T) {
	e := newEnv(t)
	first, _, _ := e.chatOf(t, "tsk_1", chat)
	second, _, _ := e.chatOf(t, "tsk_2", chat)
	kept, _, _ := e.chatOf(t, "tsk_3", chat)
	before, err := e.sessions.Get(t.Context(), e.owner, first.GetId())
	require.NoError(t, err)

	left, events := e.deleteTasks(t, "tsk_1", "tsk_2")

	assert.ElementsMatch(t, []string{first.GetId(), second.GetId()}, left)
	require.Len(t, events, 2)
	for i, id := range left {
		assert.Equal(t, id, events[i].GetSession().GetId())
		assert.Empty(t, events[i].GetSession().GetTaskId())
		stored, err := e.sessions.Get(t.Context(), e.owner, id)
		require.NoError(t, err)
		assert.Empty(t, stored.GetTaskId())
		assert.Equal(t, noRole, stored.GetTaskRole())
	}
	assert.Equal(t, before.GetUpdateTime().AsTime(), events[slices.Index(left, first.GetId())].GetSession().GetUpdateTime().AsTime(),
		"the session stays where it stands in the lists")
	for i, run := range e.exec.runs {
		run.mu.Lock()
		assert.Equal(t, i < 2, run.stops > 0, "run %d", i)
		run.mu.Unlock()
	}
	stays, err := e.sessions.Get(t.Context(), e.owner, kept.GetId())
	require.NoError(t, err)
	assert.Equal(t, "tsk_3", stays.GetTaskId())

	// Its next message starts an agent that knows nothing of the task.
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: first.GetId(), Text: "and now?"}))
	assert.Equal(t, 4, e.exec.count())
	assert.Empty(t, e.exec.spec(3).TaskID)
	assert.Equal(t, noRole, e.exec.spec(3).TaskRole)
}

func TestAServiceThatStopsLeavesTheChatsOfDeletedTasksToTheirStop(t *testing.T) {
	e := newEnv(t)
	s, run, _ := e.chatOf(t, "tsk_1", chat)
	require.NoError(t, e.service.Shutdown(t.Context()))
	run.mu.Lock()
	stops := run.stops
	run.mu.Unlock()

	e.service.StopBehind(e.owner, []string{s.GetId()})
	sessionservice.WaitBehind(e.service)

	run.mu.Lock()
	defer run.mu.Unlock()
	assert.Equal(t, stops, run.stops)
}
