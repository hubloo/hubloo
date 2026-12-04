package sessionservice_test

import (
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/sessionservice"
)

func TestAnIdleAgentThatDiesIsOnlyForgotten(t *testing.T) {
	for _, state := range []hubloov1.SessionState{waiting, done} {
		var logs syncBuffer
		e := newEnvLogged(t, sqlitetest.Open(t), fakeMachine{}, zerolog.New(&logs))
		s, run := e.create(t)
		run.emit(executor.StateChanged{State: state})
		e.session(t, s.GetId(), inState(state))

		run.exit(executor.ExitLost)

		require.Eventually(t, func() bool { return strings.Contains(logs.String(), "idle agent lost") },
			waitFor, time.Millisecond)
		got, err := e.service.Get(t.Context(), e.owner, s.GetId())
		require.NoError(t, err)
		assert.Equal(t, state, got.GetState())
		assert.Equal(t, 1, e.exec.count(), "an idle agent is not started again")
		require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go"}))
		e.exec.next(t)
	}
}

func TestAnAgentLostWhileAQuestionWaitsIsStartedAgainWithItsQueue(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	queued := &hubloov1.Item{Id: "exec_q", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_q", Text: "later", Queued: true,
	}}}
	run.emit(executor.ItemUpserted{Item: queued},
		executor.PermissionPending{Request: &hubloov1.PermissionRequest{RequestId: "per_1"}},
		executor.StateChanged{State: waiting})
	e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) > 0 })

	run.exit(executor.ExitLost)

	again := e.exec.next(t)
	require.Eventually(t, func() bool { return len(again.messages()) == 1 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{id: "msg_q", text: "later", again: true}}, again.messages())
}

func TestANewEffortWaitsForTheTurnOfAQuestionThenStartsTheAgentAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	question := &hubloov1.PermissionRequest{RequestId: "per_1"}
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.ItemUpserted{Item: helloItem()},
		executor.StateChanged{State: working}, executor.PermissionPending{Request: question})
	e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) > 0 })
	effort := "max"

	resp, err := e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: s.GetId(), Effort: &effort})

	require.NoError(t, err)
	assert.True(t, resp.GetEffortPending())
	assert.True(t, resp.GetSession().GetEffortPending())
	assert.Equal(t, 1, e.exec.count(), "the turn waiting for an answer goes on")
	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Len(t, got.GetPendingPermissions(), 1, "the question still waits")

	run.emit(executor.PermissionResolved{Request: question, Allowed: true}, executor.StateChanged{State: working},
		executor.StateChanged{State: waiting})

	e.exec.next(t)
	spec := e.exec.spec(1)
	assert.Equal(t, "max", spec.Settings.GetEffort())
	assert.Equal(t, "claude-1", spec.Resume)
	e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return !s.GetEffortPending() })
}

func TestTheSessionOfTheAgentIsClaimedBeforeItStarts(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)

	claimed, started, err := e.sessions.ExecutorSessionID(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	spec := e.exec.spec(0)
	assert.Equal(t, claimed, spec.AgentSessionID, "the agent takes the identifier the session claimed")
	assert.Empty(t, spec.Resume)
	assert.False(t, started)
	found, err := e.sessions.GetByExecutorSessionID(t.Context(), e.owner, claimed)
	require.NoError(t, err)
	assert.Equal(t, s.GetId(), found.GetId())

	// Stopped before it ever started, the agent starts the claimed session again rather than resume
	// one that does not exist; once it started, it resumes it.
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go"}))
	run := e.exec.next(t)
	assert.Empty(t, e.exec.spec(1).Resume)
	assert.Equal(t, claimed, e.exec.spec(1).AgentSessionID)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: claimed}, executor.StateChanged{State: waiting})
	e.session(t, s.GetId(), inState(waiting))
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "more"}))
	e.exec.next(t)
	assert.Equal(t, claimed, e.exec.spec(2).Resume)
}

func TestCreateFailsWhenTheSessionOfTheAgentCannotBeNamed(t *testing.T) {
	e := newEnv(t)
	e.exec.newIDErr = errBoom

	_, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work})

	require.ErrorIs(t, err, errBoom)
}

func TestTheAgentChangingItsModeChangesTheSettings(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)

	run.emit(executor.ModeChanged{Mode: "acceptEdits"}, executor.ModeChanged{Mode: "acceptEdits"})

	got := e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return s.GetSettings().GetPermissionMode() == "acceptEdits" })
	assert.Equal(t, "opus", got.GetSettings().GetModel())
}

func TestAPermissionComesWithTheWaitingStateInOneEvent(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))

	run.emit(executor.PermissionPending{Request: &hubloov1.PermissionRequest{RequestId: "per_1"}},
		executor.StateChanged{State: waiting},
		executor.Live{Event: &hubloov1.LiveEvent{Change: &hubloov1.LiveEvent_Activity{Activity: &hubloov1.Activity{}}}})

	var sessions []*hubloov1.Session
	e.frame(t, func(f *hubloov1.ServerFrame) bool {
		if sess := f.GetEvent().GetSession(); sess != nil && len(sess.GetPendingPermissions()) > 0 {
			sessions = append(sessions, sess)
		}
		return f.GetLive().GetActivity() != nil
	})
	require.Len(t, sessions, 1)
	assert.Equal(t, waiting, sessions[0].GetState())
}

func TestCreateKeepsTheFirstMessageTheAgentCannotTake(t *testing.T) {
	e := newEnv(t)
	e.exec.failStarts(errBoom)

	failedStart, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work, Text: "hi", ClientMessageId: "msg_a"})
	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)
	e.exec.failStarts(nil)
	e.exec.sendErr = errBoom
	failedSend, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work, Text: "hello", ClientMessageId: "msg_b"})
	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)

	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: failedStart.GetId()})
	require.NoError(t, err)
	require.Len(t, items.GetItems(), 2)
	assert.Equal(t, "hi", items.GetItems()[0].GetUserMessage().GetText())
	assert.Equal(t, "msg_a", items.GetItems()[0].GetUserMessage().GetClientMessageId())
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_START_FAILED, items.GetItems()[1].GetNotice().GetKind())
	items, err = e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: failedSend.GetId()})
	require.NoError(t, err)
	require.Len(t, items.GetItems(), 1)
	assert.Equal(t, "hello", items.GetItems()[0].GetUserMessage().GetText())
}

func TestTheQueuedMessagesGoToTheAgentStartedAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	queued := &hubloov1.Item{Id: "exec_q", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_q", Text: "later", Queued: true,
	}}}
	run.emit(executor.StateChanged{State: working}, executor.ItemUpserted{Item: queued})
	stored := e.frame(t, isItem).GetEvent().GetItem()

	run.exit(executor.ExitLost)

	again := e.exec.next(t)
	require.Eventually(t, func() bool { return len(again.messages()) == 2 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{continued: true}, {id: "msg_q", text: "later", again: true}}, again.messages(),
		"the agent goes on with its turn, then takes the message queued behind it")
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, stored.GetId(), items.GetItems()[0].GetId())
	assert.Nil(t, items.GetItems()[0].GetContent(), "the queued item of the dead agent is withdrawn")
}

func TestTheQueuedMessagesGoToTheAgentStartedAgainHoweverManyItemsCameSince(t *testing.T) {
	e := newEnv(t)
	_, run := e.create(t)
	queued := &hubloov1.Item{Id: "exec_q", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_q", Text: "later", Queued: true,
	}}}
	run.emit(executor.StateChanged{State: working}, executor.ItemUpserted{Item: queued})
	e.frame(t, isItem)
	run.emit(manyItems(240, "still at work")...)
	e.frame(t, func(f *hubloov1.ServerFrame) bool {
		return f.GetEvent().GetItem().GetAgentText().GetText() == "still at work"
	})

	run.exit(executor.ExitLost)

	again := e.exec.next(t)
	require.Eventually(t, func() bool { return len(again.messages()) == 2 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{continued: true}, {id: "msg_q", text: "later", again: true}}, again.messages(),
		"the agent goes on with its turn, then takes the message queued behind it")
}

func TestStoppingStartsTheResumesOver(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	for range sessionservice.MaxResumes {
		run.emit(executor.StateChanged{State: working})
		e.session(t, s.GetId(), inState(working))
		run.exit(executor.ExitLost)
		run = e.exec.next(t)
	}

	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go"}))
	run = e.exec.next(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	run.exit(executor.ExitLost)

	e.exec.next(t)
	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.NotEqual(t, failed, got.GetState())
}

func TestAnArchiveWhoseAgentCannotStopCanBeGivenAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.mu.Lock()
	run.stopErr = errBoom
	run.mu.Unlock()
	req := &hubloov1.ArchiveSessionRequest{SessionId: s.GetId(), CommandId: "cmd_a"}

	require.ErrorIs(t, e.service.Archive(t.Context(), e.owner, req), errBoom)
	run.mu.Lock()
	run.stopErr = nil
	run.mu.Unlock()
	require.NoError(t, e.service.Archive(t.Context(), e.owner, req))

	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.True(t, got.GetArchived())
}

func TestARepeatSentWhileTheFirstRunsWaitsForIt(t *testing.T) {
	e := newEnv(t)
	gate := make(chan struct{})
	e.exec.gate = gate
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work})
	require.NoError(t, err)
	run := e.exec.next(t)
	req := &hubloov1.SendMessageRequest{SessionId: s.GetId(), ClientMessageId: "msg_2", Text: "once"}

	var wg sync.WaitGroup
	errs := make([]error, 2)
	for i := range errs {
		wg.Go(func() { errs[i] = e.service.Send(t.Context(), e.owner, req) })
	}
	close(gate)
	wg.Wait()

	require.NoError(t, errs[0])
	require.NoError(t, errs[1])
	assert.Equal(t, []sent{{id: "msg_2", text: "once"}}, run.messages())
}

func TestResumePrunesTheOldCommands(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	req := &hubloov1.InterruptSessionRequest{SessionId: s.GetId(), CommandId: "cmd_i"}
	require.NoError(t, e.service.Interrupt(t.Context(), e.owner, req))
	_, err := e.db.ExecContext(t.Context(), "UPDATE commands SET created_at = 0")
	require.NoError(t, err)

	require.NoError(t, e.service.Resume(t.Context()))
	require.NoError(t, e.service.Interrupt(t.Context(), e.owner, req))

	run.mu.Lock()
	defer run.mu.Unlock()
	assert.Equal(t, 2, run.interrupts, "a pruned command applies again")
}

func TestANewEffortStartsAWaitingAgentAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: waiting})
	e.session(t, s.GetId(), inState(waiting))
	effort := "max"

	resp, err := e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: s.GetId(), Effort: &effort})

	require.NoError(t, err)
	assert.False(t, resp.GetEffortPending())
	e.exec.next(t)
	spec := e.exec.spec(1)
	assert.Equal(t, "max", spec.Settings.GetEffort())
	assert.Equal(t, "claude-1", spec.Resume)
}

func TestAModelLeftToTheMachineStartsAWaitingAgentAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: waiting})
	e.session(t, s.GetId(), inState(waiting))
	model := ""

	resp, err := e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: s.GetId(), Model: &model})

	require.NoError(t, err)
	assert.False(t, resp.GetEffortPending())
	e.exec.next(t)
	spec := e.exec.spec(1)
	assert.Empty(t, spec.Settings.GetModel(), "the agent reads the model of the settings of the machine as it starts")
	assert.Equal(t, "claude-1", spec.Resume)
}

func TestAModelLeftToTheMachineWaitsForTheAgentAtWork(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.ItemUpserted{Item: helloItem()},
		executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	model := ""

	resp, err := e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: s.GetId(), Model: &model})

	require.NoError(t, err)
	assert.True(t, resp.GetEffortPending(), "the agent at work takes it at its next start")
	assert.Equal(t, 1, e.exec.count())
	run.emit(executor.StateChanged{State: waiting})
	e.exec.next(t)
	assert.Empty(t, e.exec.spec(1).Settings.GetModel())
	e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return !s.GetEffortPending() })
}

func TestAnAgentThatCannotStartAgainFailsAndKeepsTheQueue(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	queued := &hubloov1.Item{Id: "exec_q", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_q", Text: "later", Queued: true,
	}}}
	run.emit(executor.StateChanged{State: working}, executor.ItemUpserted{Item: queued})
	e.frame(t, isItem)
	e.exec.failStarts(errBoom)

	run.exit(executor.ExitLost)

	e.session(t, s.GetId(), inState(failed))
	require.Eventually(t, func() bool {
		items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
		require.NoError(t, err)
		last := items.GetItems()[len(items.GetItems())-1]
		return last.GetUserMessage().GetText() == "later" && !last.GetUserMessage().GetQueued()
	}, waitFor, time.Millisecond)
}

func TestAPendingEffortWaitsForTheMessagesQueuedDuringTheTurn(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.ItemUpserted{Item: helloItem()},
		executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	effort := "max"
	resp, err := e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: s.GetId(), Effort: &effort})
	require.NoError(t, err)
	require.True(t, resp.GetEffortPending())
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_next", Text: "next",
	}))
	next := &hubloov1.Item{Id: "exec_next", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_next", Text: "next", Queued: true,
	}}}
	run.emit(executor.ItemUpserted{Item: next})
	e.frame(t, isItem)

	// The turn ends with "next" still in the queue: the agent takes it before any restart.
	run.emit(executor.StateChanged{State: waiting})
	taken := &hubloov1.Item{Id: "exec_next", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_next", Text: "next",
	}}}
	run.emit(executor.ItemUpserted{Item: taken}, executor.StateChanged{State: working}, executor.StateChanged{State: waiting})

	e.exec.next(t)
	assert.Equal(t, 2, e.exec.count(), "one restart, once the queue is empty")
	assert.Contains(t, run.messages(), sent{id: "msg_next", text: "next"})
	assert.Equal(t, "max", e.exec.spec(1).Settings.GetEffort())
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	for _, it := range items.GetItems() {
		assert.False(t, it.GetUserMessage().GetQueued(), "no message stays queued")
	}
}

// helloItem is the item the agent makes of the first message of the session create gives it.
func helloItem() *hubloov1.Item {
	return &hubloov1.Item{Id: "exec_hello", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_1", Text: "hello",
	}}}
}

func TestAQueuedMessageTakesItsPlaceWhenTheAgentTakesIt(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ItemUpserted{Item: helloItem()}, executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	queued := &hubloov1.Item{Id: "exec_q", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_q", Text: "later", Queued: true,
	}}}
	run.emit(executor.ItemUpserted{Item: queued})
	first := e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetUserMessage().GetQueued() }).
		GetEvent().GetItem()
	answer := &hubloov1.Item{Id: "exec_a", Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "Hello."}}}
	run.emit(executor.ItemUpserted{Item: answer}, executor.TurnEnded{}, executor.StateChanged{State: waiting})

	taken := &hubloov1.Item{Id: "exec_q", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_q", Text: "later",
	}}}
	reply := &hubloov1.Item{Id: "exec_r", Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "Later."}}}
	run.emit(executor.ItemUpserted{Item: taken}, executor.StateChanged{State: working}, executor.ItemUpserted{Item: reply})
	e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetAgentText().GetText() == "Later." })

	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	var order []string
	for _, it := range items.GetItems() {
		switch {
		case it.GetId() == first.GetId():
			assert.Nil(t, it.GetContent(), "the queued item is withdrawn")
		case it.GetUserMessage() != nil:
			assert.False(t, it.GetUserMessage().GetQueued())
			order = append(order, it.GetUserMessage().GetText())
		case it.GetAgentText() != nil:
			order = append(order, it.GetAgentText().GetText())
		}
	}
	assert.Equal(t, []string{"hello", "Hello.", "later", "Later."}, order)
	// Later updates of the message change the item it took.
	run.emit(executor.ItemUpserted{Item: taken})
	again := e.frame(t, isItem).GetEvent().GetItem()
	assert.Equal(t, items.GetItems()[len(items.GetItems())-2].GetId(), again.GetId())
}

func TestAPendingEffortWaitsForAMessageGivenButNotYetTaken(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.ItemUpserted{Item: helloItem()},
		executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	effort := "max"
	_, err := e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: s.GetId(), Effort: &effort})
	require.NoError(t, err)
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_next", Text: "next",
	}))

	// The turn ends before the agent made an item of "next": the agent is about to take it, and is
	// not idle.
	run.emit(executor.StateChanged{State: waiting})
	e.session(t, s.GetId(), inState(waiting))
	next := &hubloov1.Item{Id: "exec_next", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_next", Text: "next",
	}}}
	run.emit(executor.ItemUpserted{Item: next}, executor.StateChanged{State: working}, executor.StateChanged{State: waiting})

	e.exec.next(t)
	assert.Equal(t, 2, e.exec.count(), "one restart, once the agent took the message")
	assert.Contains(t, run.messages(), sent{id: "msg_next", text: "next"})
}

// The import of the history of another user releases what it made of a conversation once the
// service records it for a session: when a session is created, duplicated or forked, and when its
// agent says which conversation it started.
func TestEveryConversationRecordedIsToldToTheImportOnceKept(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	claimed, _, err := e.sessions.ExecutorSessionID(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: waiting})
	e.session(t, s.GetId(), inState(waiting))
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	duplicate, err := e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	duplicated, _, err := e.sessions.ExecutorSessionID(t.Context(), e.owner, duplicate.GetId())
	require.NoError(t, err)
	e.exec.forkID = "claude-fork"

	_, err = e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.NoError(t, err)

	assert.Equal(t, []string{
		e.owner + "/" + claimed, e.owner + "/claude-1", e.owner + "/" + duplicated, e.owner + "/claude-fork",
	}, e.claims.all())
}

func TestAUnitOfWorkUndoneTellsTheImportNothing(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	before := e.claims.all()
	_, err := e.db.ExecContext(t.Context(), "CREATE TRIGGER refuse BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT, 'refused'); END")
	require.NoError(t, err)

	_, err = e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: s.GetId()})

	require.Error(t, err)
	assert.Equal(t, before, e.claims.all())
}
