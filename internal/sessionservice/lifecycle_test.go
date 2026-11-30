package sessionservice_test

import (
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/sessionservice"
)

func TestAnIdleAgentThatDiesIsOnlyForgotten(t *testing.T) {
	for _, state := range []hubloov1.SessionState{waiting, done} {
		e := newEnv(t)
		s, run := e.create(t)
		run.emit(executor.StateChanged{State: state},
			executor.PermissionPending{Request: &hubloov1.PermissionRequest{RequestId: "per_1"}})
		e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) > 0 })

		run.exit(executor.ExitLost)

		got := e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) == 0 })
		assert.Equal(t, state, got.GetState())
		assert.Equal(t, 1, e.exec.count(), "an idle agent is not started again")
		require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go"}))
		e.exec.next(t)
	}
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

	_, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: "/work"})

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

	failedStart, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: "/work", Text: "hi", ClientMessageId: "msg_a"})
	require.NoError(t, err)
	e.exec.failStarts(nil)
	e.exec.sendErr = errBoom
	failedSend, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: "/work", Text: "hello", ClientMessageId: "msg_b"})
	require.NoError(t, err)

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
	require.Eventually(t, func() bool { return len(again.messages()) == 1 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{id: "msg_q", text: "later"}}, again.messages())
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, stored.GetId(), items.GetItems()[0].GetId())
	assert.Nil(t, items.GetItems()[0].GetContent(), "the queued item of the dead agent is withdrawn")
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
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: "/work"})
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
