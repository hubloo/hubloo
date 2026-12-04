package sessionservice_test

import (
	"context"
	"database/sql"
	"slices"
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

func TestACreateWhoseFollowHangsReturnsAfterTheTimeout(t *testing.T) {
	e := newEnv(t)
	e.inspector.followGate = make(chan struct{})
	sessionservice.SetResumeTimeouts(e.service, 100*time.Millisecond, time.Minute)

	start := time.Now()
	e.create(t)

	assert.Less(t, time.Since(start), waitFor)
	e.inspector.mu.Lock()
	defer e.inspector.mu.Unlock()
	require.NotEmpty(t, e.inspector.followCtxErrs)
	require.ErrorIs(t, e.inspector.followCtxErrs[0], context.DeadlineExceeded)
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
	require.Eventually(t, func() bool { return len(run.messages()) == 2 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{continued: true}, {id: "msg_q", text: "later", again: true}}, run.messages(),
		"the next start goes on with the cut turn and gives the message")
	assert.Equal(t, []hubloov1.NoticeKind{hubloov1.NoticeKind_NOTICE_KIND_CONTINUED_AFTER_RESTART}, notices(t, again, s.GetId()))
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
	assert.Equal(t, []sent{{continued: true}, {id: "msg_q", text: "later", again: true}, {id: "msg_now", text: "now"}}, run.messages())
	items, err := after.service.ListItems(t.Context(), after.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	var notices []hubloov1.NoticeKind
	for _, it := range items.GetItems() {
		if n := it.GetNotice(); n != nil {
			notices = append(notices, n.GetKind())
		}
	}
	assert.Equal(t, []hubloov1.NoticeKind{hubloov1.NoticeKind_NOTICE_KIND_CONTINUED_AFTER_RESTART}, notices)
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

// given is the item of a message of the user an agent was given, as the executor says it.
func given(id, clientMessageID, text string, queued bool) *hubloov1.Item {
	return &hubloov1.Item{Id: id, Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: clientMessageID, Text: text, Queued: queued, Unacknowledged: true,
	}}}
}

// untaken returns the texts of the messages of the user of a session no agent said it took.
func untaken(t *testing.T, e *env, sessionID string) []string {
	t.Helper()
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: sessionID})
	require.NoError(t, err)
	var texts []string
	for _, it := range items.GetItems() {
		if m := it.GetUserMessage(); m.GetUnacknowledged() {
			texts = append(texts, m.GetText())
		}
	}
	return texts
}

// stoppedWhileGiven leaves in db a session whose agent was at work when the service stopped, with
// a message it took, one it was given but had not taken yet, then one queued, and returns it.
func stoppedWhileGiven(t *testing.T, db *sql.DB) *hubloov1.Session {
	t.Helper()
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"},
		executor.ItemUpserted{Item: given("exec_0", "msg_1", "hello", false)}, executor.StateChanged{State: working},
		executor.Taken{ItemIDs: []string{"exec_0"}},
		executor.ItemUpserted{Item: given("exec_1", "msg_given", "in flight", false)},
		executor.ItemUpserted{Item: given("exec_q", "msg_q", "later", true)})
	require.Eventually(t, func() bool {
		return len(userMessages(t, before, s.GetId())) == 3 && len(untaken(t, before, s.GetId())) == 2
	}, waitFor, time.Millisecond)
	before.session(t, s.GetId(), inState(working))
	stopBefore(t, before)
	return s
}

func TestAMessageTheAgentNeverTookIsGivenAgainAfterARestartBeforeTheQueue(t *testing.T) {
	db := sqlitetest.Open(t)
	s := stoppedWhileGiven(t, db)
	after := newEnvWith(t, db, fakeMachine{})

	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)

	run := after.exec.next(t)
	require.Eventually(t, func() bool { return len(run.messages()) == 2 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{id: "msg_given", text: "in flight", again: true}, {id: "msg_q", text: "later", again: true}}, run.messages(),
		"the message the agent never took first, then the queue, the one it took never: given again, the message the agent never took opens the turn anew")
	assert.Equal(t, []queuedText{{text: "hello"}}, userMessages(t, after, s.GetId()),
		"the items of the messages given again make way for those of the new agent")
	assert.Equal(t, []hubloov1.NoticeKind{hubloov1.NoticeKind_NOTICE_KIND_RESUMED_AFTER_RESTART}, notices(t, after, s.GetId()))

	// The new agent says it was given them, takes the first, then the service stops again.
	run.emit(executor.ItemUpserted{Item: given("exec_a", "msg_given", "in flight", false)},
		executor.ItemUpserted{Item: given("exec_b", "msg_q", "later", true)},
		executor.Taken{ItemIDs: []string{"exec_a"}})
	require.Eventually(t, func() bool { return len(untaken(t, after, s.GetId())) == 1 }, waitFor, time.Millisecond)
	stopBefore(t, after)
	again := newEnvWith(t, db, fakeMachine{})

	require.NoError(t, again.service.Resume(t.Context()))
	sessionservice.WaitResumed(again.service)

	next := again.exec.next(t)
	require.Eventually(t, func() bool { return len(next.messages()) == 2 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{continued: true}, {id: "msg_q", text: "later", again: true}}, next.messages(),
		"a message taken is given once: the agent goes on with the turn it opened")
	assert.Equal(t, []queuedText{{text: "hello"}, {text: "in flight"}}, userMessages(t, again, s.GetId()))
}

func TestAMessageTheAgentNeverTookIsGivenAgainWhenTheAgentIsLost(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ItemUpserted{Item: given("exec_1", "msg_1", "hello", false)}, executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))

	run.exit(executor.ExitLost)

	again := e.exec.next(t)
	require.Eventually(t, func() bool { return len(again.messages()) == 1 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{id: "msg_1", text: "hello", again: true}}, again.messages())
}

func TestAnAgentThatEndsLeavesNoMessageToGiveAgain(t *testing.T) {
	for name, end := range map[string]func(*env, *hubloov1.Session, *fakeRun){
		"stopped": func(e *env, s *hubloov1.Session, _ *fakeRun) {
			require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
		},
		"failed": func(_ *env, _ *hubloov1.Session, run *fakeRun) { run.exit(executor.ExitFailed) },
	} {
		e := newEnv(t)
		s, run := e.create(t)
		run.emit(executor.ItemUpserted{Item: given("exec_1", "msg_1", "hello", false)},
			executor.ItemUpserted{Item: given("exec_q", "msg_q", "later", true)})
		require.Eventually(t, func() bool { return len(untaken(t, e, s.GetId())) == 2 }, waitFor, time.Millisecond, name)

		end(e, s, run)

		require.Eventually(t, func() bool {
			return slices.Equal(untaken(t, e, s.GetId()), []string{"later"})
		}, waitFor, time.Millisecond, name)
	}
}

func TestAnAgentStartedOutsideARecoverySettlesTheMessagesOfThePreviousOne(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	// The agent ended its turn but was stopped with the service before it said it took the message.
	run.emit(executor.ItemUpserted{Item: given("exec_1", "msg_old", "old", false)}, executor.StateChanged{State: waiting})
	require.Eventually(t, func() bool { return slices.Equal(untaken(t, before, s.GetId()), []string{"old"}) },
		waitFor, time.Millisecond)
	before.session(t, s.GetId(), inState(waiting))
	stopBefore(t, before)
	after := newEnvWith(t, db, fakeMachine{})
	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)

	require.NoError(t, after.service.Send(t.Context(), after.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), Text: "new", ClientMessageId: "msg_new",
	}))
	first := after.exec.next(t)

	assert.Empty(t, untaken(t, after, s.GetId()), "the message of the agent before is settled")
	first.emit(executor.StateChanged{State: working})
	after.session(t, s.GetId(), inState(working))
	first.exit(executor.ExitLost)
	again := after.exec.next(t)
	after.session(t, s.GetId(), inState(hubloov1.SessionState_SESSION_STATE_INTERRUPTED))
	require.Eventually(t, func() bool { return len(again.messages()) == 1 }, waitFor, time.Millisecond)
	assert.Never(t, func() bool {
		return slices.ContainsFunc(again.messages(), func(m sent) bool { return !m.continued })
	}, 100*time.Millisecond, time.Millisecond, "a recovery never gives a message of an agent before the one it replaces")
	assert.True(t, again.messages()[0].continued, "the agent goes on with the turn it was in")
}
