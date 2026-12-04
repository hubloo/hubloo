package sessionservice_test

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/sessionservice"
)

// noticeItems returns the notices of the conversation of a session, in order.
func noticeItems(t *testing.T, e *env, sessionID string) []*hubloov1.Notice {
	t.Helper()
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: sessionID})
	require.NoError(t, err)
	var out []*hubloov1.Notice
	for _, it := range items.GetItems() {
		if n := it.GetNotice(); n != nil {
			out = append(out, n)
		}
	}
	return out
}

// neverContinued fails when the run is asked to go on with a turn.
func neverContinued(t *testing.T, run *fakeRun) {
	t.Helper()
	assert.Never(t, func() bool {
		for _, m := range run.messages() {
			if m.continued {
				return true
			}
		}
		return false
	}, 100*time.Millisecond, time.Millisecond, "no turn to go on with")
}

func TestAnAgentAtWorkWhenTheServiceStoppedGoesOnWithItsTurn(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: working})
	before.session(t, s.GetId(), inState(working))
	stopBefore(t, before)
	after := newEnvWith(t, db, fakeMachine{})

	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)

	again := after.exec.next(t)
	require.Eventually(t, func() bool { return len(again.messages()) == 1 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{continued: true}}, again.messages())
	assert.Equal(t, "claude-1", after.exec.spec(0).Resume, "the agent goes on in its own conversation")
	notices := noticeItems(t, after, s.GetId())
	require.Len(t, notices, 1)
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_CONTINUED_AFTER_RESTART, notices[0].GetKind())
	assert.Contains(t, notices[0].GetText(), "picks up its turn", "an app that does not know the kind shows its text")
}

func TestATurnTheStopOfTheServiceInterruptsIsGoneOnWithAfterTheRestart(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: working})
	before.session(t, s.GetId(), inState(working))
	// The agent ends its turn as interrupted as the service stops it, as the runner does.
	run.mu.Lock()
	run.stopUpdates = []executor.Update{executor.TurnEnded{Error: true}, executor.StateChanged{State: waiting}}
	run.mu.Unlock()

	stopBefore(t, before)

	stopped, err := before.service.Get(t.Context(), before.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, working, stopped.GetState(), "the turn the stop interrupts is not over")
	after := newEnvWith(t, db, fakeMachine{})
	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)
	again := after.exec.next(t)
	require.Eventually(t, func() bool { return len(again.messages()) == 1 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{continued: true}}, again.messages())
	assert.Equal(t, []hubloov1.NoticeKind{hubloov1.NoticeKind_NOTICE_KIND_CONTINUED_AFTER_RESTART}, notices(t, after, s.GetId()))
}

func TestAQuestionTheStopOfTheServiceDropsIsToldLostRatherThanGoneOnWith(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	request := &hubloov1.PermissionRequest{RequestId: "per_1"}
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: working},
		executor.PermissionPending{Request: request})
	before.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) > 0 })
	// As the runner does, the agent drops its question, works again for an instant, then ends its
	// turn as interrupted.
	run.mu.Lock()
	run.stopUpdates = []executor.Update{
		executor.PermissionResolved{Request: request},
		executor.StateChanged{State: working},
		executor.TurnEnded{Error: true},
		executor.StateChanged{State: waiting},
	}
	run.mu.Unlock()

	stopBefore(t, before)

	stopped, err := before.service.Get(t.Context(), before.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, waiting, stopped.GetState())
	assert.Len(t, stopped.GetPendingPermissions(), 1, "the question is kept for the next start to tell")
	after := newEnvWith(t, db, fakeMachine{})
	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)
	assert.Equal(t, []hubloov1.NoticeKind{hubloov1.NoticeKind_NOTICE_KIND_QUESTION_LOST}, notices(t, after, s.GetId()))
	assert.Zero(t, after.exec.count(), "no agent goes on with a question nobody answered")
}

func TestAnAgentStartingWhenTheServiceStoppedHasNoTurnToGoOnWith(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, _ := before.create(t)
	before.session(t, s.GetId(), inState(hubloov1.SessionState_SESSION_STATE_STARTING))
	stopBefore(t, before)
	after := newEnvWith(t, db, fakeMachine{})

	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)

	neverContinued(t, after.exec.next(t))
	assert.Equal(t, []hubloov1.NoticeKind{hubloov1.NoticeKind_NOTICE_KIND_RESUMED_AFTER_RESTART}, notices(t, after, s.GetId()))
}

func TestAnAgentThatCannotGoOnWithATurnIsOnlyStartedAgain(t *testing.T) {
	db := sqlitetest.Open(t)
	s := workingWithQueue(t, db)
	after := newEnvWith(t, db, fakeMachine{})
	after.exec.bare = true

	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)

	run := after.exec.next(t)
	require.Eventually(t, func() bool { return len(run.messages()) == 1 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{id: "msg_q", text: "later", again: true}}, run.messages())
	notices := noticeItems(t, after, s.GetId())
	require.Len(t, notices, 1)
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_RESUMED_AFTER_RESTART, notices[0].GetKind())
	assert.Empty(t, notices[0].GetText())
}

func TestALostAgentGoesOnWithTheTurnItWasIn(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))

	run.exit(executor.ExitLost)

	again := e.exec.next(t)
	require.Eventually(t, func() bool { return len(again.messages()) == 1 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{continued: true}}, again.messages())
	notice := e.frame(t, isNotice).GetEvent().GetItem().GetNotice()
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_CONTINUED_AFTER_CRASH, notice.GetKind())
	assert.Contains(t, notice.GetText(), "picks up its turn")
}

func TestALostAgentThatHadNotBegunATurnIsOnlyStartedAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	e.session(t, s.GetId(), inState(hubloov1.SessionState_SESSION_STATE_STARTING))

	run.exit(executor.ExitLost)

	again := e.exec.next(t)
	notice := e.frame(t, isNotice).GetEvent().GetItem().GetNotice()
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_RESUMED_AFTER_CRASH, notice.GetKind())
	neverContinued(t, again)
}

func TestALostAgentThatCannotGoOnWithATurnIsOnlyStartedAgain(t *testing.T) {
	e := newEnv(t)
	e.exec.bare = true
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))

	run.exit(executor.ExitLost)

	again := e.exec.next(t)
	notice := e.frame(t, isNotice).GetEvent().GetItem().GetNotice()
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_RESUMED_AFTER_CRASH, notice.GetKind())
	neverContinued(t, again)
}

func TestAnAgentLostBeforeItCouldGoOnLeavesTheTurnToTheNext(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	e.exec.mu.Lock()
	e.exec.sendErr = executor.ErrStopped
	e.exec.mu.Unlock()

	run.exit(executor.ExitLost)
	again := e.exec.next(t)
	e.exec.mu.Lock()
	e.exec.sendErr = nil
	e.exec.mu.Unlock()
	again.exit(executor.ExitLost)

	third := e.exec.next(t)
	require.Eventually(t, func() bool { return len(third.messages()) == 1 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{continued: true}}, third.messages(), "the turn is still to go on with")
	assert.Empty(t, again.messages(), "the agent lost before it went on")
}
