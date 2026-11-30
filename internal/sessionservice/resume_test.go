package sessionservice_test

import (
	"context"
	"database/sql"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/sessionservice"
)

// stopBefore stops the service of before without a word to its sessions, as a crash does.
func stopBefore(t *testing.T, before *env) {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), waitFor)
	defer cancel()
	require.NoError(t, before.service.Shutdown(ctx))
}

// workingWithQueue leaves in db a session whose agent was at work with a message queued behind its
// turn when the service stopped, and returns it.
func workingWithQueue(t *testing.T, db *sql.DB) *hubloov1.Session {
	t.Helper()
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	queued := &hubloov1.Item{Id: "exec_q", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_q", Text: "later", Queued: true,
	}}}
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: working},
		executor.ItemUpserted{Item: queued})
	before.frame(t, isItem)
	before.session(t, s.GetId(), inState(working))
	stopBefore(t, before)
	return s
}

func TestResumeReturnsWithoutWaitingForTheFollowingOfManySessions(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	first, run := before.create(t)
	run.emit(executor.StateChanged{State: waiting})
	before.session(t, first.GetId(), inState(waiting))
	const sessions = 100
	for range sessions - 1 {
		_, err := before.service.Duplicate(t.Context(), before.owner, &hubloov1.DuplicateSessionRequest{SessionId: first.GetId()})
		require.NoError(t, err)
	}
	stopBefore(t, before)
	after := newEnvWith(t, db, fakeMachine{})
	gate := make(chan struct{})
	after.inspector.followGate = gate

	started := time.Now()
	require.NoError(t, after.service.Resume(t.Context()))

	assert.Less(t, time.Since(started), 5*time.Second, "the start waits for no follow")
	got, err := after.service.Get(t.Context(), after.owner, first.GetId())
	require.NoError(t, err)
	assert.Nil(t, got.GetGit(), "a session not followed yet has no git state")
	list, err := after.service.List(t.Context(), after.owner, &hubloov1.ListSessionsRequest{PageSize: sessions})
	require.NoError(t, err)
	assert.Len(t, list.GetSessions(), sessions)
	close(gate)
	sessionservice.WaitResumed(after.service)
	after.inspector.mu.Lock()
	defer after.inspector.mu.Unlock()
	assert.Len(t, after.inspector.followed, sessions, "every session is followed in the background")
	assert.LessOrEqual(t, after.inspector.mostFollowing, 4, "a few sessions are followed at once")
	assert.Empty(t, after.inspector.followCtxErrs)
}

func TestAFollowThatHangsIsGivenUpAfterItsTimeout(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	run.emit(executor.StateChanged{State: waiting})
	before.session(t, s.GetId(), inState(waiting))
	stopBefore(t, before)
	after := newEnvWith(t, db, fakeMachine{})
	after.inspector.followGate = make(chan struct{})
	sessionservice.SetResumeTimeouts(after.service, 200*time.Millisecond, time.Minute)

	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)

	after.inspector.mu.Lock()
	defer after.inspector.mu.Unlock()
	require.Len(t, after.inspector.followCtxErrs, 1)
	require.ErrorIs(t, after.inspector.followCtxErrs[0], context.DeadlineExceeded)
}

func TestAnAgentThatTakesTooLongToStartAgainFailsItsSession(t *testing.T) {
	db := sqlitetest.Open(t)
	s := workingWithQueue(t, db)
	after := newEnvWith(t, db, fakeMachine{})
	after.exec.startGate = make(chan struct{})
	sessionservice.SetResumeTimeouts(after.service, time.Minute, 500*time.Millisecond)

	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)

	got, err := after.service.Get(t.Context(), after.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, hubloov1.SessionState_SESSION_STATE_FAILED, got.GetState())
	assert.Equal(t, sessionservice.CodeStartFailed, got.GetFailure().GetCode())
	assert.Equal(t, []hubloov1.NoticeKind{hubloov1.NoticeKind_NOTICE_KIND_START_FAILED}, notices(t, after, s.GetId()))
	assert.Equal(t, []queuedText{{text: "later"}}, userMessages(t, after, s.GetId()),
		"the message the agent never got is kept in the conversation")
}

func TestShutdownCancelsTheBackgroundWorkOfResume(t *testing.T) {
	db := sqlitetest.Open(t)
	s := workingWithQueue(t, db)
	after := newEnvWith(t, db, fakeMachine{})
	after.inspector.followGate = make(chan struct{})
	after.exec.startGate = make(chan struct{})
	require.NoError(t, after.service.Resume(t.Context()))
	require.Eventually(t, func() bool {
		after.inspector.mu.Lock()
		defer after.inspector.mu.Unlock()
		return after.inspector.following == 1
	}, waitFor, time.Millisecond)

	ctx, cancel := context.WithTimeout(t.Context(), waitFor)
	defer cancel()
	require.NoError(t, after.service.Shutdown(ctx))

	assert.Zero(t, after.exec.count(), "no agent starts once the service stops")
	got, err := after.service.Get(t.Context(), after.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, hubloov1.SessionState_SESSION_STATE_INTERRUPTED, got.GetState(), "left for the next start")
	assert.Empty(t, notices(t, after, s.GetId()))
	assert.Equal(t, []queuedText{{text: "later", queued: true}}, userMessages(t, after, s.GetId()),
		"the message stays queued")
	after.inspector.mu.Lock()
	require.Len(t, after.inspector.followCtxErrs, 1)
	require.ErrorIs(t, after.inspector.followCtxErrs[0], context.Canceled)
	after.inspector.mu.Unlock()

	again := newEnvWith(t, db, fakeMachine{})
	require.NoError(t, again.service.Resume(t.Context()))
	sessionservice.WaitResumed(again.service)

	run := again.exec.next(t)
	require.Eventually(t, func() bool { return len(run.messages()) == 1 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{id: "msg_q", text: "later"}}, run.messages(), "the next start gives the message")
	assert.Equal(t, []hubloov1.NoticeKind{hubloov1.NoticeKind_NOTICE_KIND_RESUMED_AFTER_RESTART}, notices(t, again, s.GetId()))
}

func TestAMessageSentWhileTheSessionRecoversComesAfterTheRecovery(t *testing.T) {
	db := sqlitetest.Open(t)
	s := workingWithQueue(t, db)
	after := newEnvWith(t, db, fakeMachine{})
	gate := make(chan struct{})
	after.exec.startGate = gate
	require.NoError(t, after.service.Resume(t.Context()))

	done := make(chan error, 1)
	go func() {
		done <- after.service.Send(t.Context(), after.owner, &hubloov1.SendMessageRequest{
			SessionId: s.GetId(), Text: "now", ClientMessageId: "msg_now",
		})
	}()
	select {
	case err := <-done:
		t.Fatalf("the message went before the agent started again: %v", err)
	case <-time.After(50 * time.Millisecond):
	}
	close(gate)
	require.NoError(t, <-done)

	run := after.exec.next(t)
	assert.Equal(t, 1, after.exec.count(), "one agent, started again")
	assert.Equal(t, "claude-1", after.exec.spec(0).Resume)
	assert.Equal(t, []sent{{id: "msg_q", text: "later"}, {id: "msg_now", text: "now"}}, run.messages())
	items, err := after.service.ListItems(t.Context(), after.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	var notices []hubloov1.NoticeKind
	for _, it := range items.GetItems() {
		if n := it.GetNotice(); n != nil {
			notices = append(notices, n.GetKind())
		}
	}
	assert.Equal(t, []hubloov1.NoticeKind{hubloov1.NoticeKind_NOTICE_KIND_RESUMED_AFTER_RESTART}, notices)
}

func TestAStopWhileTheSessionWaitsToRecoverLeavesItStopped(t *testing.T) {
	db := sqlitetest.Open(t)
	s := workingWithQueue(t, db)
	after := newEnvWith(t, db, fakeMachine{})
	gate := make(chan struct{})
	after.exec.startGate = gate
	require.NoError(t, after.service.Resume(t.Context()))

	stopped := make(chan error, 1)
	go func() {
		stopped <- after.service.Stop(t.Context(), after.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()})
	}()
	close(gate)
	require.NoError(t, <-stopped)

	run := after.exec.next(t)
	run.mu.Lock()
	defer run.mu.Unlock()
	assert.Equal(t, 1, run.stops, "the agent started again is stopped after it")
	got, err := after.service.Get(t.Context(), after.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, waiting, got.GetState())
}

func TestASessionDeletedWhileItStartsBeingFollowedIsUnfollowed(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	run.emit(executor.StateChanged{State: waiting})
	before.session(t, s.GetId(), inState(waiting))
	stopBefore(t, before)
	after := newEnvWith(t, db, fakeMachine{})
	gate := make(chan struct{})
	after.inspector.followGate = gate
	require.NoError(t, after.service.Resume(t.Context()))
	require.Eventually(t, func() bool {
		after.inspector.mu.Lock()
		defer after.inspector.mu.Unlock()
		return after.inspector.following == 1
	}, waitFor, time.Millisecond)

	require.NoError(t, after.service.Delete(t.Context(), after.owner, &hubloov1.DeleteSessionRequest{SessionId: s.GetId()}))
	close(gate)
	sessionservice.WaitResumed(after.service)

	assert.Nil(t, after.inspector.session(s.GetId()))
}

func TestAQuestionLostInTheStopIsDroppedBeforeResumeReturns(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	run.emit(executor.StateChanged{State: waiting}, executor.PermissionPending{Request: &hubloov1.PermissionRequest{RequestId: "per_1"}})
	before.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) > 0 })
	stopBefore(t, before)
	_, err := db.ExecContext(t.Context(), "UPDATE sessions SET pending_permissions = x'070a057065725f31' WHERE id = ?", s.GetId())
	require.NoError(t, err)
	after := newEnvWith(t, db, fakeMachine{})
	after.exec.startGate = make(chan struct{})

	require.NoError(t, after.service.Resume(t.Context()))

	got, err := after.service.Get(t.Context(), after.owner, s.GetId())
	require.NoError(t, err)
	assert.Empty(t, got.GetPendingPermissions())
	assert.Equal(t, waiting, got.GetState())
	items, err := after.service.ListItems(t.Context(), after.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	last := items.GetItems()[len(items.GetItems())-1]
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_QUESTION_LOST, last.GetNotice().GetKind())
}

// notices returns the kinds of the notices of the conversation of a session, in order.
func notices(t *testing.T, e *env, sessionID string) []hubloov1.NoticeKind {
	t.Helper()
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: sessionID})
	require.NoError(t, err)
	var kinds []hubloov1.NoticeKind
	for _, it := range items.GetItems() {
		if n := it.GetNotice(); n != nil {
			kinds = append(kinds, n.GetKind())
		}
	}
	return kinds
}

// queuedText is a message of the user in a conversation, and whether it waits in the queue.
type queuedText struct {
	text   string
	queued bool
}

// userMessages returns the messages of the user in the conversation of a session, in order.
func userMessages(t *testing.T, e *env, sessionID string) []queuedText {
	t.Helper()
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: sessionID})
	require.NoError(t, err)
	var messages []queuedText
	for _, it := range items.GetItems() {
		if m := it.GetUserMessage(); m != nil {
			messages = append(messages, queuedText{text: m.GetText(), queued: m.GetQueued()})
		}
	}
	return messages
}
