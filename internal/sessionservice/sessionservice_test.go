package sessionservice_test

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/agenttools/builtin"
	"github.com/hubloo/hubloo/internal/bus/memory"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/datadir"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	historysqlite "github.com/hubloo/hubloo/internal/history/sqlite"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/importer"
	"github.com/hubloo/hubloo/internal/inspector"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/machine"
	menusqlite "github.com/hubloo/hubloo/internal/menu/sqlite"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/serverkey"
	serverkeymocks "github.com/hubloo/hubloo/internal/serverkey/mocks"
	"github.com/hubloo/hubloo/internal/session"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/store"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
	"github.com/hubloo/hubloo/internal/user"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/internal/workspace"
	workspacemocks "github.com/hubloo/hubloo/internal/workspace/mocks"
)

const (
	working = hubloov1.SessionState_SESSION_STATE_WORKING
	waiting = hubloov1.SessionState_SESSION_STATE_WAITING
	done    = hubloov1.SessionState_SESSION_STATE_DONE
	failed  = hubloov1.SessionState_SESSION_STATE_FAILED
)

func isSession(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetSession() != nil }

func isItem(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem() != nil }

func TestCreateStartsTheAgentWithTheFirstMessage(t *testing.T) {
	e := newEnv(t)

	s, run := e.create(t)

	assert.Equal(t, hubloov1.SessionState_SESSION_STATE_STARTING, s.GetState())
	assert.Equal(t, "mch_test", s.GetMachineId())
	assert.Equal(t, sessionservice.DefaultKind, s.GetKind())
	assert.Equal(t, map[string]string{"ANTHROPIC_API_KEY": ""}, s.GetSettings().GetEnv())
	assert.Equal(t, []sent{{id: "msg_1", text: "hello"}}, run.messages())
	spec := e.exec.spec(0)
	assert.Equal(t, work, spec.Cwd)
	assert.Equal(t, s.GetId(), spec.SessionID)
	assert.Equal(t, e.owner, spec.UserID)
	assert.Equal(t, "sk-secret", spec.Settings.GetEnv()["ANTHROPIC_API_KEY"])
	created := e.frame(t, isSession)
	assert.Empty(t, created.GetEvent().GetSession().GetSettings().GetEnv()["ANTHROPIC_API_KEY"])
}

func TestCreateAnswersBeforeItsAgentStarts(t *testing.T) {
	e := newEnv(t)
	gate := make(chan struct{})
	e.exec.startGate = gate

	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "first", ClientMessageId: "msg_1",
	})

	require.NoError(t, err)
	assert.Equal(t, hubloov1.SessionState_SESSION_STATE_STARTING, s.GetState())
	assert.Equal(t, s.GetId(), e.frame(t, isSession).GetEvent().GetSession().GetId(),
		"the session shows while its agent starts")
	assert.Zero(t, e.exec.count())
	// A message sent while the agent starts comes after the first, whichever reaches the agent first.
	second := make(chan error, 1)
	go func() {
		second <- e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
			SessionId: s.GetId(), Text: "second", ClientMessageId: "msg_2",
		})
	}()
	close(gate)
	require.NoError(t, <-second)
	sessionservice.WaitBehind(e.service)
	assert.Equal(t, []sent{{id: "msg_1", text: "first"}, {id: "msg_2", text: "second"}}, e.exec.next(t).messages())
	assert.Equal(t, 1, e.exec.count())
}

func TestASettingChangedWhileTheAgentStartsReachesIt(t *testing.T) {
	e := newEnv(t)
	e.exec.startGate, e.exec.entered = make(chan struct{}), make(chan struct{}, 1)
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "first", ClientMessageId: "msg_1",
		Settings: &hubloov1.SessionSettings{Model: "opus", PermissionMode: "bypassPermissions"},
	})
	require.NoError(t, err)
	<-e.exec.entered

	plan, sonnet := "plan", "sonnet"
	updated := make(chan error, 1)
	go func() {
		_, err := e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{
			SessionId: s.GetId(), PermissionMode: &plan, Model: &sonnet,
		})
		updated <- err
	}()
	// The session holds the change before its agent has started.
	e.session(t, s.GetId(), func(sess *hubloov1.Session) bool { return sess.GetSettings().GetPermissionMode() == plan })
	close(e.exec.startGate)

	require.NoError(t, <-updated)
	sessionservice.WaitBehind(e.service)
	run := e.exec.next(t)
	assert.Equal(t, "bypassPermissions", e.exec.spec(0).Settings.GetPermissionMode(), "the agent started before the change")
	run.mu.Lock()
	defer run.mu.Unlock()
	assert.Equal(t, []string{plan}, run.modes, "the agent is given the change once started")
	assert.Equal(t, []string{sonnet}, run.models)
}

func TestAStartCutShortByTheStopOfTheServiceKeepsTheMessageWithoutFailing(t *testing.T) {
	e := newEnv(t)
	e.exec.startGate, e.exec.entered = make(chan struct{}), make(chan struct{}, 1)
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "hello", ClientMessageId: "msg_1",
	})
	require.NoError(t, err)
	<-e.exec.entered

	require.NoError(t, e.service.Shutdown(t.Context()))

	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Nil(t, got.GetFailure(), "a stop of the service fails no session")
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	require.Len(t, items.GetItems(), 1)
	assert.Equal(t, "hello", items.GetItems()[0].GetUserMessage().GetText())
}

func TestCreateStartsNoAgentOnceTheServiceStopsAndKeepsTheMessage(t *testing.T) {
	e := newEnv(t)
	require.NoError(t, e.service.Shutdown(t.Context()))

	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "hello", ClientMessageId: "msg_1",
	})

	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)
	assert.Zero(t, e.exec.count())
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	require.Len(t, items.GetItems(), 1)
	assert.Equal(t, "hello", items.GetItems()[0].GetUserMessage().GetText())
	assert.False(t, items.GetItems()[0].GetUserMessage().GetQueued(), "no agent will take it: the user sends it again")
}

func TestCreateKeepsTheSecretsInsideTheService(t *testing.T) {
	e := newEnv(t)
	settings := &hubloov1.SessionSettings{
		Env:                map[string]string{"ANTHROPIC_API_KEY": "sk-secret"},
		Credentials:        map[string]string{"github": "ghu-token"},
		ClaudeSettingsJson: `{"env":{"X":"y"}}`,
	}

	s, err := e.service.Create(identity.WithLocal(t.Context()), e.owner, &hubloov1.CreateSessionRequest{Cwd: work, Settings: settings})
	require.NoError(t, err)
	e.exec.next(t)
	listed, err := e.service.List(t.Context(), e.owner, &hubloov1.ListSessionsRequest{})
	require.NoError(t, err)
	stored, err := e.sessions.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	spec := e.exec.spec(0)

	for _, read := range []*hubloov1.Session{s, listed.GetSessions()[0]} {
		assert.Equal(t, map[string]string{"ANTHROPIC_API_KEY": ""}, read.GetSettings().GetEnv())
		assert.Equal(t, map[string]string{"github": ""}, read.GetSettings().GetCredentials())
		assert.Empty(t, read.GetSettings().GetClaudeSettingsJson())
	}
	assert.True(t, proto.Equal(settings, stored.GetSettings()), "the service keeps the whole snapshot")
	assert.Empty(t, spec.Settings.GetCredentials(), "the agent never gets a credential")
	assert.NotContains(t, spec.Settings.String(), "ghu-token")
	assert.JSONEq(t, `{"env":{"X":"y"}}`, spec.Settings.GetClaudeSettingsJson())
	journaled := e.frame(t, isSession).GetEvent().GetSession()
	assert.NotContains(t, journaled.String(), "sk-secret")
	assert.NotContains(t, journaled.String(), "ghu-token")
}

func TestCreateTwiceWithTheSameMessageAnswersTheFirstSession(t *testing.T) {
	e := newEnv(t)
	first, _ := e.create(t)

	again, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "hello", ClientMessageId: "msg_1",
	})

	require.NoError(t, err)
	assert.Equal(t, first.GetId(), again.GetId())
	assert.Equal(t, 1, e.exec.count())
	listed, err := e.service.List(t.Context(), e.owner, &hubloov1.ListSessionsRequest{})
	require.NoError(t, err)
	assert.Len(t, listed.GetSessions(), 1)
}

func TestCreateRefusesWhatTheAppGotWrong(t *testing.T) {
	e := newEnv(t)
	file := filepath.Join(t.TempDir(), "notes.txt")
	require.NoError(t, os.WriteFile(file, nil, 0o600))
	cases := map[string]*hubloov1.CreateSessionRequest{
		"no folder":      {},
		"relative":       {Cwd: "work"},
		"unknown kind":   {Cwd: work, Kind: "codex"},
		"unknown effort": {Cwd: work, Settings: &hubloov1.SessionSettings{Effort: "huge"}},
		"unknown mode":   {Cwd: work, Settings: &hubloov1.SessionSettings{PermissionMode: "yolo"}},
		"blank model":    {Cwd: work, Settings: &hubloov1.SessionSettings{Model: " "}},
		"spaced model":   {Cwd: work, Settings: &hubloov1.SessionSettings{Model: "claude opus"}},
		"control model":  {Cwd: work, Settings: &hubloov1.SessionSettings{Model: "opus\n"}},
		"missing folder": {Cwd: filepath.Join(t.TempDir(), "missing")},
		"file":           {Cwd: file},
	}
	for name, req := range cases {
		_, err := e.service.Create(t.Context(), e.owner, req)

		require.ErrorIs(t, err, sessionservice.ErrInvalidArgument, name)
	}
	assert.Zero(t, e.exec.count())
}

func TestARepeatedCreateAnswersItsSessionOnceItsFolderIsGone(t *testing.T) {
	e := newEnv(t)
	folder := filepath.Join(t.TempDir(), "app")
	require.NoError(t, os.Mkdir(folder, 0o700))
	req := &hubloov1.CreateSessionRequest{Cwd: folder, ClientMessageId: "msg_once"}
	first, err := e.service.Create(t.Context(), e.owner, req)
	require.NoError(t, err)
	e.exec.next(t)
	require.NoError(t, os.Remove(folder))

	again, err := e.service.Create(t.Context(), e.owner, req)

	require.NoError(t, err)
	assert.Equal(t, first.GetId(), again.GetId())
}

func TestCreateTakesTheModelsOfEveryFamilyProviderAndGateway(t *testing.T) {
	e := newEnv(t)
	for _, model := range []string{
		"", "default", "opus", "sonnet[1m]", "opusplan", "claude-haiku-5-5", "claude-fable-5",
		"us.anthropic.claude-sonnet-5-v1:0", "claude-opus-5@20261001",
		"arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/abc",
		// A menu entry of no known family: a deployment of Foundry, a model of a gateway.
		"my-foundry-deployment", "gpt-proxy/large",
	} {
		_, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
			Cwd: work, Settings: &hubloov1.SessionSettings{Model: model},
		})
		require.NoError(t, err, model)
		e.exec.next(t)
	}
}

func TestCreateFailsWhenTheMachineCannotBeRead(t *testing.T) {
	e := newEnvWith(t, sqlitetest.Open(t), fakeMachine{err: errBoom})

	_, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work})

	require.ErrorIs(t, err, errBoom)
}

func TestCreateFailsForAnUnknownUser(t *testing.T) {
	e := newEnv(t)

	_, err := e.service.Create(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz", &hubloov1.CreateSessionRequest{Cwd: work})

	require.ErrorIs(t, err, user.ErrNotFound)
}

// isNotice matches the event of a notice.
func isNotice(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetNotice() != nil }

func TestASessionWhoseAgentCannotStartFailsAndSaysWhy(t *testing.T) {
	cases := map[string]struct {
		err  error
		kind hubloov1.NoticeKind
		code string
	}{
		"claude missing": {fmt.Errorf("check claude: %w", compat.ErrClaudeNotFound), hubloov1.NoticeKind_NOTICE_KIND_CLAUDE_NOT_FOUND, "CLAUDE_NOT_FOUND"},
		"claude too old": {fmt.Errorf("check claude: %w", compat.ErrClaudeTooOld), hubloov1.NoticeKind_NOTICE_KIND_CLAUDE_TOO_OLD, "CLAUDE_TOO_OLD"},
		"anything else":  {errBoom, hubloov1.NoticeKind_NOTICE_KIND_START_FAILED, sessionservice.CodeStartFailed},
		"conversation missing": {
			fmt.Errorf("resume: %w", executor.ErrConversationNotFound),
			hubloov1.NoticeKind_NOTICE_KIND_CONVERSATION_NOT_FOUND, "CONVERSATION_NOT_FOUND",
		},
	}
	for name, c := range cases {
		e := newEnv(t)
		e.exec.failStarts(c.err)

		created, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work, Text: "hi"})

		require.NoError(t, err, name)
		sessionservice.WaitBehind(e.service)
		s, err := e.service.Get(t.Context(), e.owner, created.GetId())
		require.NoError(t, err, name)
		assert.Equal(t, failed, s.GetState(), name)
		assert.Equal(t, c.kind, s.GetFailure().GetKind(), name)
		assert.Equal(t, c.code, s.GetFailure().GetCode(), name)
		notice := e.frame(t, isNotice).GetEvent().GetItem().GetNotice()
		assert.Equal(t, c.kind, notice.GetKind(), name)
		assert.Equal(t, c.code, notice.GetCode(), name)
		assert.Empty(t, notice.GetText(), name)
		// The message is kept with the notice of the failure: it is sent, and its repeat, as when the
		// answer was lost, keeps no second one.
		again := &hubloov1.SendMessageRequest{SessionId: s.GetId(), ClientMessageId: "msg_again", Text: "again"}
		require.NoError(t, e.service.Send(t.Context(), e.owner, again), name)
		require.NoError(t, e.service.Send(t.Context(), e.owner, again), name)
		assert.Equal(t, 1, countMessages(t, e, s.GetId(), "again"), name)
	}
}

// countMessages counts the messages of the user of text in the conversation of a session.
func countMessages(t *testing.T, e *env, sessionID, text string) int {
	t.Helper()
	count := 0
	for _, entry := range conversationOrder(t, e, sessionID) {
		if entry == text {
			count++
		}
	}
	return count
}

func TestASendWhoseFailureCannotBeRecordedIsNotSent(t *testing.T) {
	e := newEnv(t)
	e.exec.failStarts(errBoom)
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work})
	require.NoError(t, err)
	_, err = e.db.ExecContext(t.Context(),
		"CREATE TRIGGER refuse BEFORE INSERT ON items BEGIN SELECT RAISE(ABORT, 'refused'); END")
	require.NoError(t, err)
	req := &hubloov1.SendMessageRequest{SessionId: s.GetId(), ClientMessageId: "msg_lost", Text: "again"}

	require.ErrorIs(t, e.service.Send(t.Context(), e.owner, req), sessionservice.ErrUnavailable,
		"the message is kept nowhere: it is not sent")

	_, err = e.db.ExecContext(t.Context(), "DROP TRIGGER refuse")
	require.NoError(t, err)
	require.NoError(t, e.service.Send(t.Context(), e.owner, req), "sent again under its identifier, it is kept")
	assert.Equal(t, 1, countMessages(t, e, s.GetId(), "again"))
}

func TestTwoSendsOfAMessageWhileTheAgentFailsToStartKeepItOnce(t *testing.T) {
	e := newEnv(t)
	e.exec.failStarts(errBoom)
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work})
	require.NoError(t, err)
	gate := make(chan struct{})
	e.exec.mu.Lock()
	e.exec.startGate = gate
	e.exec.mu.Unlock()
	req := &hubloov1.SendMessageRequest{SessionId: s.GetId(), ClientMessageId: "msg_twice", Text: "twice"}

	errs := make(chan error, 2)
	var sends sync.WaitGroup
	for range 2 {
		sends.Go(func() { errs <- e.service.Send(t.Context(), e.owner, req) })
	}
	close(gate)
	sends.Wait()
	close(errs)

	for err := range errs {
		require.NoError(t, err)
	}
	assert.Equal(t, 1, countMessages(t, e, s.GetId(), "twice"))
}

func TestAFailureIsDroppedOnceTheAgentWorksAgain(t *testing.T) {
	e := newEnv(t)
	e.exec.failStarts(errBoom)
	created, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work})
	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)
	s, err := e.service.Get(t.Context(), e.owner, created.GetId())
	require.NoError(t, err)
	require.NotNil(t, s.GetFailure())
	e.exec.failStarts(nil)

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "again"}))
	e.exec.next(t).emit(executor.StateChanged{State: working})

	got := e.session(t, s.GetId(), inState(working))
	assert.Nil(t, got.GetFailure())
}

func TestTheUpdatesOfTheAgentAreKeptAndPublished(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	text := &hubloov1.Item{Id: "exec_1", SessionId: s.GetId(), Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{}}}
	full := proto.CloneOf(text)
	full.GetAgentText().Text = "Hello world"

	run.emit(
		executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"},
		executor.StateChanged{State: working},
		executor.ItemUpserted{Item: text},
		executor.Live{Event: &hubloov1.LiveEvent{Change: &hubloov1.LiveEvent_TextDelta{TextDelta: &hubloov1.TextDelta{ItemId: "exec_1", Text: "Hello"}}}},
		executor.Live{Event: &hubloov1.LiveEvent{Change: &hubloov1.LiveEvent_TextDelta{TextDelta: &hubloov1.TextDelta{ItemId: "exec_1", Text: " world"}}}},
		executor.Live{Event: &hubloov1.LiveEvent{Change: &hubloov1.LiveEvent_TextDelta{TextDelta: &hubloov1.TextDelta{ItemId: "unknown", Text: "x"}}}},
		executor.Live{Event: &hubloov1.LiveEvent{Change: &hubloov1.LiveEvent_Activity{Activity: &hubloov1.Activity{Phase: hubloov1.ActivityPhase_ACTIVITY_PHASE_RECEIVING}}}},
		executor.ItemUpserted{Item: full},
		executor.Tasks{},
		executor.TurnEnded{},
		executor.StateChanged{State: waiting},
	)

	first := e.frame(t, isItem).GetEvent().GetItem()
	assert.NotEqual(t, "exec_1", first.GetId())
	assert.Equal(t, int64(1), first.GetPosition())
	d1 := e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetLive().GetTextDelta() != nil }).GetLive()
	d2 := e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetLive().GetTextDelta() != nil }).GetLive()
	activity := e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetLive().GetActivity() != nil }).GetLive()
	second := e.frame(t, isItem).GetEvent().GetItem()
	assert.Equal(t, s.GetId(), d1.GetSessionId())
	assert.Equal(t, first.GetId(), d1.GetTextDelta().GetItemId())
	assert.Equal(t, int64(0), d1.GetTextDelta().GetOffset())
	assert.Equal(t, int64(5), d2.GetTextDelta().GetOffset())
	assert.Equal(t, s.GetId(), activity.GetSessionId())
	assert.Equal(t, first.GetId(), second.GetId())
	assert.Equal(t, "Hello world", second.GetAgentText().GetText())
	got := e.session(t, s.GetId(), inState(waiting))
	assert.True(t, got.GetUnread())
	resume, _, err := e.sessions.ExecutorSessionID(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, "claude-1", resume)
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	require.Len(t, items.GetItems(), 1)
	assert.Equal(t, "Hello world", items.GetItems()[0].GetAgentText().GetText())
}

func TestMarkReadClearsTheUnreadFlagUntilTheAgentWritesAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	plan := &hubloov1.Item{Id: "exec_1", Content: &hubloov1.Item_Plan{Plan: &hubloov1.Plan{Text: "1. do"}}}
	run.emit(executor.ItemUpserted{Item: plan})
	e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return s.GetUnread() })

	require.NoError(t, e.service.MarkRead(t.Context(), e.owner, &hubloov1.MarkReadRequest{SessionId: s.GetId(), CommandId: "cmd_r"}))
	require.NoError(t, e.service.MarkRead(t.Context(), e.owner, &hubloov1.MarkReadRequest{SessionId: s.GetId(), CommandId: "cmd_r"}))
	read, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.False(t, read.GetUnread())
	require.NoError(t, e.service.MarkRead(t.Context(), e.owner, &hubloov1.MarkReadRequest{SessionId: s.GetId()}))

	run.emit(executor.ItemUpserted{Item: &hubloov1.Item{Id: "exec_2", AgentId: "sub", Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "sub-agent"}}}})
	run.emit(executor.ItemUpserted{Item: &hubloov1.Item{Id: "exec_3", Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "answer"}}}})
	e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return s.GetUnread() })
	require.ErrorIs(t, e.service.MarkRead(t.Context(), e.owner, &hubloov1.MarkReadRequest{SessionId: "ses_unknown"}), session.ErrNotFound)
}

func TestAQuestionOfTheAgentWaitsForItsAnswer(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	first := &hubloov1.PermissionRequest{RequestId: "per_1", ToolName: "Bash"}
	second := &hubloov1.PermissionRequest{RequestId: "per_2", ToolName: "AskUserQuestion"}

	run.emit(executor.PermissionPending{Request: first}, executor.PermissionPending{Request: second})
	got := e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) > 0 })
	assert.Equal(t, "per_1", got.GetPendingPermissions()[0].GetRequestId())
	assert.True(t, got.GetUnread())

	req := &hubloov1.AnswerPermissionRequest{SessionId: s.GetId(), RequestId: "per_1", Allow: true, Always: true, Message: "ok", CommandId: "cmd_a"}
	require.NoError(t, e.service.Answer(t.Context(), e.owner, req))
	require.NoError(t, e.service.Answer(t.Context(), e.owner, req))
	run.emit(executor.PermissionResolved{Request: first, Allowed: true})
	e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return s.GetPendingPermissions()[0].GetRequestId() == "per_2" })
	run.emit(executor.PermissionResolved{Request: second})
	e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) == 0 })

	run.mu.Lock()
	assert.Equal(t, []executor.Answer{{RequestID: "per_1", Allow: true, Always: true, Message: "ok"}}, run.answers)
	run.mu.Unlock()
}

func TestAnswerGivesTheAgentTheAnswersAndTheFeedbackOnce(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	question := &hubloov1.PermissionRequest{
		RequestId: "per_1", ToolName: "AskUserQuestion", Kind: hubloov1.PermissionKind_PERMISSION_KIND_QUESTION,
		Questions: []*hubloov1.Question{{Question: "Which library?", Options: []*hubloov1.QuestionOption{{Label: "luxon"}}}},
	}
	plan := &hubloov1.PermissionRequest{RequestId: "per_2", ToolName: "ExitPlanMode", Kind: hubloov1.PermissionKind_PERMISSION_KIND_PLAN, Plan: "## Fix"}
	run.emit(executor.PermissionPending{Request: question}, executor.PermissionPending{Request: plan})
	got := e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) == 2 })
	assert.Equal(t, "Which library?", got.GetPendingPermissions()[0].GetQuestions()[0].GetQuestion())
	assert.Equal(t, "## Fix", got.GetPendingPermissions()[1].GetPlan())
	answers := []*hubloov1.QuestionAnswer{{Question: "Which library?", Labels: []string{"luxon"}, Text: "v3"}}

	answered := &hubloov1.AnswerPermissionRequest{SessionId: s.GetId(), RequestId: "per_1", Allow: true, Answers: answers, CommandId: "cmd_a"}
	require.NoError(t, e.service.Answer(t.Context(), e.owner, answered))
	require.NoError(t, e.service.Answer(t.Context(), e.owner, answered))
	run.emit(executor.PermissionResolved{Request: question, Allowed: true})
	got = e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) == 1 })
	assert.Equal(t, hubloov1.PermissionKind_PERMISSION_KIND_PLAN, got.GetPendingPermissions()[0].GetKind())
	sentBack := &hubloov1.AnswerPermissionRequest{SessionId: s.GetId(), RequestId: "per_2", Feedback: "Test it first.", CommandId: "cmd_b"}
	require.NoError(t, e.service.Answer(t.Context(), e.owner, sentBack))

	run.mu.Lock()
	defer run.mu.Unlock()
	require.Len(t, run.answers, 2)
	assert.Equal(t, "per_1", run.answers[0].RequestID)
	assert.True(t, run.answers[0].Allow)
	assert.True(t, proto.Equal(answers[0], run.answers[0].Answers[0]))
	assert.Equal(t, executor.Answer{RequestID: "per_2", Feedback: "Test it first."}, run.answers[1])
}

func TestAnAnswerThatDoesNotFitItsQuestionIsRefused(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	answers := []*hubloov1.QuestionAnswer{{Question: "Which library?", Labels: []string{"luxon"}}}

	for _, req := range []*hubloov1.AnswerPermissionRequest{
		{SessionId: s.GetId(), RequestId: "per_1", Allow: true, Feedback: "later", CommandId: "cmd_a"},
		{SessionId: s.GetId(), RequestId: "per_1", Answers: answers, CommandId: "cmd_a"},
	} {
		require.ErrorIs(t, e.service.Answer(t.Context(), e.owner, req), sessionservice.ErrInvalidArgument)
	}
	run.mu.Lock()
	run.answerErr = executor.ErrInvalidAnswer
	run.mu.Unlock()
	req := &hubloov1.AnswerPermissionRequest{SessionId: s.GetId(), RequestId: "per_1", Allow: true, Answers: answers, CommandId: "cmd_a"}
	require.ErrorIs(t, e.service.Answer(t.Context(), e.owner, req), sessionservice.ErrInvalidArgument)
	run.mu.Lock()
	run.answerErr = nil
	run.mu.Unlock()
	// The refused command was forgotten: the app may give it again, fixed.
	require.NoError(t, e.service.Answer(t.Context(), e.owner, req))
}

func TestAnAnswerTheAgentNoLongerWaitsForIsRefused(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.mu.Lock()
	run.answerErr = executor.ErrUnknownPermission
	run.mu.Unlock()
	req := &hubloov1.AnswerPermissionRequest{SessionId: s.GetId(), RequestId: "per_9", CommandId: "cmd_a"}

	require.ErrorIs(t, e.service.Answer(t.Context(), e.owner, req), sessionservice.ErrPermissionNotFound)
	run.mu.Lock()
	run.answerErr = errBoom
	run.mu.Unlock()
	// The failed command was forgotten: the app may give it again.
	require.ErrorIs(t, e.service.Answer(t.Context(), e.owner, req), sessionservice.ErrUnavailable)

	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	require.ErrorIs(t, e.service.Answer(t.Context(), e.owner, req), sessionservice.ErrPermissionNotFound)
}

func TestSendGivesTheAgentTheMessageOnce(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	req := &hubloov1.SendMessageRequest{SessionId: s.GetId(), ClientMessageId: "msg_2", Text: "more", Now: true}

	require.NoError(t, e.service.Send(t.Context(), e.owner, req))
	require.NoError(t, e.service.Send(t.Context(), e.owner, req))

	assert.Equal(t, []sent{{id: "msg_1", text: "hello"}, {id: "msg_2", text: "more", now: true}}, run.messages())
	require.ErrorIs(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: " "}),
		sessionservice.ErrInvalidArgument)
	require.ErrorIs(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: "ses_x", Text: "a"}),
		session.ErrNotFound)
}

func TestASendTheAgentRefusesCanBeGivenAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.mu.Lock()
	run.sendErr = errBoom
	run.mu.Unlock()
	req := &hubloov1.SendMessageRequest{SessionId: s.GetId(), ClientMessageId: "msg_2", Text: "more"}

	require.ErrorIs(t, e.service.Send(t.Context(), e.owner, req), sessionservice.ErrUnavailable)
	run.mu.Lock()
	run.sendErr = nil
	run.mu.Unlock()
	require.NoError(t, e.service.Send(t.Context(), e.owner, req))

	assert.Len(t, run.messages(), 2)
}

func TestSendStartsTheStoppedAgentAgainWhereItStopped(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))

	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId(), CommandId: "cmd_s"}))
	stopped, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, waiting, stopped.GetState())
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go on"}))

	again := e.exec.next(t)
	assert.Equal(t, "claude-1", e.exec.spec(1).Resume)
	assert.Equal(t, []sent{{text: "go on"}}, again.messages())
}

// terminalPath is the file of the conversation of the imported sessions of the tests.
const terminalPath = "/history/terminal-1.jsonl"

// imported stores a session as the import of the history leaves it, its conversation in
// terminalPath.
func (e *env) imported(t *testing.T, settings *hubloov1.SessionSettings) (*hubloov1.Session, history.ImportRepository) {
	t.Helper()
	s := &hubloov1.Session{Kind: sessionservice.DefaultKind, Cwd: work, Archived: true, Imported: true, Settings: settings}
	require.NoError(t, e.sessions.Create(t.Context(), e.owner, s))
	require.NoError(t, e.sessions.SetExecutorSessionID(t.Context(), e.owner, s.GetId(), "terminal-1"))
	imports := historysqlite.New(e.db)
	require.NoError(t, imports.Put(t.Context(), e.owner, history.ImportState{SessionID: s.GetId(), Path: terminalPath, Size: 1}))
	return s, imports
}

func TestSendTakesAnImportedSessionBackFromTheImport(t *testing.T) {
	e := newEnv(t)
	imported, imports := e.imported(t, nil)
	app := &hubloov1.SessionSettings{Model: "claude-opus-5-5", PermissionMode: "plan"}

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: imported.GetId(), Text: "go on", Settings: app,
	}))

	run := e.exec.next(t)
	assert.Equal(t, "terminal-1", e.exec.spec(0).Resume)
	assert.Equal(t, "claude-opus-5-5", e.exec.spec(0).Settings.GetModel(), "the agent runs with the settings of the app")
	assert.Equal(t, []sent{{text: "go on"}}, run.messages())
	_, err := imports.Get(t.Context(), e.owner, imported.GetId())
	require.ErrorIs(t, err, history.ErrImportNotFound)
	got, err := e.sessions.Get(t.Context(), e.owner, imported.GetId())
	require.NoError(t, err)
	assert.False(t, got.GetArchived())
	assert.True(t, got.GetImported())
	assert.True(t, proto.Equal(app, got.GetSettings()), "got %v", got.GetSettings())
}

func TestSendRefusesSettingsTheAgentCannotRunWith(t *testing.T) {
	e := newEnv(t)
	imported, imports := e.imported(t, nil)

	for _, settings := range []*hubloov1.SessionSettings{{Effort: "huge"}, {PermissionMode: "anything"}} {
		err := e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
			SessionId: imported.GetId(), Text: "go on", ClientMessageId: "msg_1", Settings: settings,
		})

		require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)
	}
	assert.Zero(t, e.exec.count())
	_, err := imports.Get(t.Context(), e.owner, imported.GetId())
	require.NoError(t, err, "the import still owns the session")
	got, err := e.sessions.Get(t.Context(), e.owner, imported.GetId())
	require.NoError(t, err)
	assert.True(t, got.GetArchived())
	assert.Empty(t, got.GetSettings().GetEffort())
	assert.Empty(t, got.GetSettings().GetPermissionMode())
}

func TestSendKeepsTheSettingsAnImportedSessionHas(t *testing.T) {
	e := newEnv(t)
	own := &hubloov1.SessionSettings{Model: "claude-sonnet"}
	imported, _ := e.imported(t, own)

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: imported.GetId(), Text: "go on", Settings: &hubloov1.SessionSettings{Model: "claude-haiku"},
	}))

	e.exec.next(t)
	got, err := e.sessions.Get(t.Context(), e.owner, imported.GetId())
	require.NoError(t, err)
	assert.Equal(t, "claude-sonnet", got.GetSettings().GetModel())
}

func TestSendRefusesASessionItsTerminalStillWrites(t *testing.T) {
	e := newEnv(t)
	imported, imports := e.imported(t, nil)
	e.watcher.set(terminalPath, true)

	err := e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: imported.GetId(), Text: "go on", ClientMessageId: "msg_1",
		Settings: &hubloov1.SessionSettings{Model: "claude-haiku"},
	})

	require.ErrorIs(t, err, sessionservice.ErrSessionLive)
	assert.Zero(t, e.exec.count())
	_, err = imports.Get(t.Context(), e.owner, imported.GetId())
	require.NoError(t, err, "the import still owns the session")
	got, err := e.sessions.Get(t.Context(), e.owner, imported.GetId())
	require.NoError(t, err)
	assert.True(t, got.GetArchived())
	assert.Empty(t, got.GetSettings().GetModel())

	e.watcher.set(terminalPath, false)
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: imported.GetId(), Text: "go on", ClientMessageId: "msg_1",
	}))
	assert.Equal(t, []sent{{id: "msg_1", text: "go on"}}, e.exec.next(t).messages(), "the refused message is sent once it can")
}

func TestARelaunchedSessionChangesWhenItIsRelaunched(t *testing.T) {
	e := newEnv(t)
	imported, _ := e.imported(t, &hubloov1.SessionSettings{Model: "claude-sonnet"})
	imported.Archived = false
	written := time.Date(2024, 3, 1, 12, 0, 0, 0, time.UTC)
	require.NoError(t, e.sessions.UpdateAt(t.Context(), e.owner, imported, written))
	before := time.Now()

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: imported.GetId(), Text: "go on"}))

	e.exec.next(t)
	got, err := e.sessions.Get(t.Context(), e.owner, imported.GetId())
	require.NoError(t, err)
	assert.False(t, got.GetUpdateTime().AsTime().Before(before), "the time of the relaunch, not of the conversation")
}

func TestSendRelaunchesAnImportedSessionAlreadyTakenBack(t *testing.T) {
	e := newEnv(t)
	imported, imports := e.imported(t, nil)
	require.NoError(t, imports.Delete(t.Context(), e.owner, imported.GetId()))
	e.watcher.set(terminalPath, true)

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: imported.GetId(), Text: "go on"}))

	e.exec.next(t)
}

func TestSendFailsWhenTheImportCannotLetGo(t *testing.T) {
	e := newEnv(t)
	imported, _ := e.imported(t, nil)
	_, err := e.db.ExecContext(t.Context(), `CREATE TRIGGER refuse BEFORE DELETE ON history_imports
		BEGIN SELECT RAISE(ABORT, 'refused'); END`)
	require.NoError(t, err)

	err = e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: imported.GetId(), Text: "go on"})

	require.ErrorContains(t, err, "take the session back from the import")
	_, err = e.db.ExecContext(t.Context(), "DROP TABLE history_imports")
	require.NoError(t, err)
	err = e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: imported.GetId(), Text: "go on"})
	require.ErrorContains(t, err, "find the import of the session")
	got, err := e.service.Get(t.Context(), e.owner, imported.GetId())
	require.NoError(t, err)
	assert.True(t, got.GetArchived(), "the unit of work keeps nothing")
	assert.Zero(t, e.exec.count())
}

// createIn creates a session working in a folder of its own, which the test may remove.
func (e *env) createIn(t *testing.T) (*hubloov1.Session, *fakeRun, string) {
	t.Helper()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: dir, Text: "hello"})
	require.NoError(t, err)
	return s, e.exec.next(t), dir
}

func TestSendRefusesASessionWhoseFolderIsGoneWhenItsAgentWouldStart(t *testing.T) {
	e := newEnv(t)
	s, _, dir := e.createIn(t)
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	require.NoError(t, os.RemoveAll(dir))

	err := e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go on", ClientMessageId: "msg_gone"})

	require.ErrorIs(t, err, sessionservice.ErrFolderMissing)
	assert.NotContains(t, err.Error(), dir, "what the folder failed on is left out")
	assert.Equal(t, 1, e.exec.count(), "no agent starts in a folder that is not there")
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.NotContains(t, fmt.Sprint(items.GetItems()), "go on")
}

func TestSendToAnAgentWorkingInAFolderThatIsGoneSaysSoOnce(t *testing.T) {
	e := newEnv(t)
	s, run, dir := e.createIn(t)
	require.NoError(t, os.RemoveAll(dir))

	for i, text := range []string{"one", "two"} {
		require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: text}))
		// The agent says it was given the message, as the executors do.
		run.emit(executor.ItemUpserted{Item: &hubloov1.Item{Id: fmt.Sprintf("exec_%d", i), Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{Text: text}}}})
	}

	assert.Equal(t, []sent{{text: "hello"}, {text: "one"}, {text: "two"}}, run.messages())
	notice := e.frame(t, isNotice).GetEvent().GetItem().GetNotice()
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_FOLDER_MISSING, notice.GetKind())
	require.Eventually(t, func() bool { return len(userMessages(t, e, s.GetId())) == 2 }, waitFor, time.Millisecond)
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	var order []string
	for _, it := range items.GetItems() {
		if it.GetNotice() != nil {
			order = append(order, it.GetNotice().GetKind().String())
		} else if m := it.GetUserMessage(); m != nil {
			order = append(order, m.GetText())
		}
	}
	assert.Equal(t, []string{"one", "NOTICE_KIND_FOLDER_MISSING", "two"}, order, "said once, after the message")
}

// conversationOrder returns the texts of the messages of the user of a session and the kinds of
// its notices, in order.
func conversationOrder(t *testing.T, e *env, sessionID string) []string {
	t.Helper()
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: sessionID})
	require.NoError(t, err)
	var order []string
	for _, it := range items.GetItems() {
		if it.GetNotice() != nil {
			order = append(order, it.GetNotice().GetKind().String())
		} else if m := it.GetUserMessage(); m != nil {
			order = append(order, m.GetText())
		}
	}
	return order
}

func TestTheFolderNoticeFollowsTheMessageItAnswersWhateverComesFirst(t *testing.T) {
	e := newEnv(t)
	s, run, dir := e.createIn(t)
	require.NoError(t, os.RemoveAll(dir))
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), Text: "one", ClientMessageId: "msg_one",
	}))

	// The item of the first message comes late, after the message the notice answers was sent.
	run.emit(executor.ItemUpserted{Item: &hubloov1.Item{Id: "exec_hello", Content: &hubloov1.Item_UserMessage{
		UserMessage: &hubloov1.UserMessage{ClientMessageId: "msg_hello", Text: "hello"},
	}}}, executor.ItemUpserted{Item: &hubloov1.Item{Id: "exec_one", Content: &hubloov1.Item_UserMessage{
		UserMessage: &hubloov1.UserMessage{ClientMessageId: "msg_one", Text: "one"},
	}}})

	e.frame(t, isNotice)
	assert.Equal(t, []string{"hello", "one", "NOTICE_KIND_FOLDER_MISSING"}, conversationOrder(t, e, s.GetId()))
}

func TestSendToAnImportedSessionWhoseConversationIsGoneKeepsTheMessage(t *testing.T) {
	e := newEnv(t)
	imported, _ := e.imported(t, nil)
	e.exec.failStarts(fmt.Errorf("resume: %w", executor.ErrConversationNotFound))

	err := e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: imported.GetId(), Text: "go on", ClientMessageId: "msg_lost",
	})

	require.NoError(t, err, "the message is kept: it is sent")
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: imported.GetId(), Text: "go on", ClientMessageId: "msg_lost",
	}), "a repeat changes nothing")
	got, err := e.service.Get(t.Context(), e.owner, imported.GetId())
	require.NoError(t, err)
	assert.Equal(t, failed, got.GetState())
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_CONVERSATION_NOT_FOUND, got.GetFailure().GetKind())
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: imported.GetId()})
	require.NoError(t, err)
	require.Len(t, items.GetItems(), 2)
	assert.Equal(t, "go on", items.GetItems()[0].GetUserMessage().GetText(), "the message is kept, before the notice")
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_CONVERSATION_NOT_FOUND, items.GetItems()[1].GetNotice().GetKind())
}

func TestAnAgentThatFindsNoConversationToResumeSaysSo(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)

	run.exitWith(executor.Exited{Reason: executor.ExitFailed, Error: "No conversation found", Cause: executor.ErrConversationNotFound})

	got := e.session(t, s.GetId(), inState(failed))
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_CONVERSATION_NOT_FOUND, got.GetFailure().GetKind())
	assert.Equal(t, "CONVERSATION_NOT_FOUND", got.GetFailure().GetCode())
	assert.Equal(t, []hubloov1.NoticeKind{hubloov1.NoticeKind_NOTICE_KIND_CONVERSATION_NOT_FOUND}, notices(t, e, s.GetId()))
}

func TestStopFailsWhenTheAgentCannotStop(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.mu.Lock()
	run.stopErr = errBoom
	run.mu.Unlock()

	err := e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()})

	require.ErrorIs(t, err, errBoom)
	run.mu.Lock()
	run.stopErr = nil
	run.mu.Unlock()
}

func TestAStoppedAgentThatFailsOnItsWayOutLeavesItsSessionWaiting(t *testing.T) {
	var logs syncBuffer
	e := newEnvLogged(t, sqlitetest.Open(t), fakeMachine{}, zerolog.New(&logs))
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working}, executor.TurnEnded{Error: true}, executor.StateChanged{State: waiting})
	e.session(t, s.GetId(), inState(waiting))
	run.mu.Lock()
	run.stopExit = &executor.Exited{Reason: executor.ExitFailed, Error: "aborted"}
	run.mu.Unlock()

	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))

	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, waiting, got.GetState())
	assert.Nil(t, got.GetFailure())
	assert.Contains(t, logs.String(), `"code":"AGENT_FAILED","message":"agent failed while it stopped"`)
	assert.NotContains(t, logs.String(), "aborted")
}

func TestStopWaitsForTheLastUpdateUntilItsContextEnds(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.mu.Lock()
	run.stopHangs = true
	run.mu.Unlock()
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	err := e.service.Stop(ctx, e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()})

	require.ErrorIs(t, err, context.Canceled)
	run.exit(executor.ExitStopped)
}

func TestInterruptReachesTheAgentThatRuns(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	req := &hubloov1.InterruptSessionRequest{SessionId: s.GetId(), CommandId: "cmd_i"}

	require.NoError(t, e.service.Interrupt(t.Context(), e.owner, req))
	require.NoError(t, e.service.Interrupt(t.Context(), e.owner, req))
	run.mu.Lock()
	assert.Equal(t, 1, run.interrupts)
	run.commandErr = errBoom
	run.mu.Unlock()
	require.ErrorIs(t, e.service.Interrupt(t.Context(), e.owner, &hubloov1.InterruptSessionRequest{SessionId: s.GetId()}),
		sessionservice.ErrUnavailable)

	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	require.NoError(t, e.service.Interrupt(t.Context(), e.owner, &hubloov1.InterruptSessionRequest{SessionId: s.GetId()}))
}

func TestUpdateRenamesAndChangesTheSettingsOfTheAgent(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	title, model, effort, mode := " Fix it ", "sonnet", "high", "plan"
	req := &hubloov1.UpdateSessionRequest{
		SessionId: s.GetId(), Title: &title, Model: &model, Effort: &effort, PermissionMode: &mode, CommandId: "cmd_u",
	}

	resp, err := e.service.Update(t.Context(), e.owner, req)
	require.NoError(t, err)
	again, err := e.service.Update(t.Context(), e.owner, req)
	require.NoError(t, err)

	got := resp.GetSession()
	assert.Equal(t, "Fix it", got.GetTitle())
	assert.Equal(t, "sonnet", got.GetSettings().GetModel())
	assert.Equal(t, "high", got.GetSettings().GetEffort())
	assert.Equal(t, "plan", got.GetSettings().GetPermissionMode())
	assert.True(t, resp.GetEffortPending(), "the starting agent takes the effort at its next start")
	assert.Equal(t, got.GetTitle(), again.GetSession().GetTitle())
	assert.False(t, again.GetEffortPending(), "a repeat changes nothing")
	run.mu.Lock()
	assert.Equal(t, []string{"sonnet"}, run.models)
	assert.Equal(t, []string{"high"}, run.efforts)
	assert.Equal(t, []string{"plan"}, run.modes)
	run.commandErr = errBoom
	run.mu.Unlock()
	// What the agent refuses still applies to its next start.
	_, err = e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: s.GetId(), Model: &model, PermissionMode: &mode})
	require.NoError(t, err)
}

func TestUpdateRefusesWhatTheAppGotWrong(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	empty, bad, model := " ", "huge", "claude opus"
	long := strings.Repeat("é", sessionservice.MaxTitleLength+1)

	for _, req := range []*hubloov1.UpdateSessionRequest{
		{SessionId: s.GetId(), Title: &empty},
		{SessionId: s.GetId(), Title: &long},
		{SessionId: s.GetId(), Model: &model},
		{SessionId: s.GetId(), Effort: &bad},
		{SessionId: s.GetId(), PermissionMode: &bad},
	} {
		_, err := e.service.Update(t.Context(), e.owner, req)
		require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)
	}
	_, err := e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: "ses_x"})
	require.ErrorIs(t, err, session.ErrNotFound)
}

func TestUpdateAcceptsTheLongestTitle(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	title := strings.Repeat("é", sessionservice.MaxTitleLength)

	updated, err := e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: s.GetId(), Title: &title})

	require.NoError(t, err)
	assert.Equal(t, title, updated.GetSession().GetTitle())
}

func TestUpdateCountsTheCharactersOfATitleAReaderSees(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	// Sixty families of seven code points each.
	title := strings.Repeat("\U0001F468\u200D\U0001F469\u200D\U0001F467\u200D\U0001F466", 60)

	updated, err := e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: s.GetId(), Title: &title})

	require.NoError(t, err)
	assert.Equal(t, title, updated.GetSession().GetTitle())
}

func TestUpdateWithoutAnAgentKeepsTheSettingsForItsNextStart(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	model := "haiku"

	_, err := e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: s.GetId(), Model: &model})
	require.NoError(t, err)
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "x"}))

	e.exec.next(t)
	assert.Equal(t, "haiku", e.exec.spec(1).Settings.GetModel())
}

func TestCompleteMarksTheSessionDoneUntilTheAgentWorksAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)

	got, err := e.service.Complete(t.Context(), e.owner, &hubloov1.CompleteSessionRequest{SessionId: s.GetId(), CommandId: "cmd_c"})
	require.NoError(t, err)
	assert.Equal(t, done, got.GetState())
	again, err := e.service.Complete(t.Context(), e.owner, &hubloov1.CompleteSessionRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, done, again.GetState())

	run.emit(executor.StateChanged{State: waiting}, executor.Tasks{})
	run.emit(executor.ItemUpserted{Item: &hubloov1.Item{Id: "exec_1", Content: &hubloov1.Item_TurnEnded{TurnEnded: &hubloov1.TurnEnded{}}}})
	e.frame(t, isItem)
	still, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, done, still.GetState())
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
}

func TestTheToolsOfTheAgentRenameAndCompleteTheSession(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)

	require.NoError(t, e.updater.SetTitle(t.Context(), e.owner, s.GetId(), "Fix the login"))
	require.NoError(t, e.updater.SetTitle(t.Context(), e.owner, s.GetId(), "Fix the login"))
	require.NoError(t, e.updater.Complete(t.Context(), e.owner, s.GetId(), "Fixed it"))
	require.NoError(t, e.updater.Complete(t.Context(), e.owner, s.GetId(), "Fixed it"))

	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, "Fix the login", got.GetTitle())
	assert.NotEqual(t, done, got.GetState(), "the session is done once the turn ends")
	assert.Equal(t, "Fixed it", got.GetSummary())
	require.ErrorIs(t, e.updater.SetTitle(t.Context(), e.owner, "ses_x", "a"), session.ErrNotFound)
	require.ErrorIs(t, e.updater.Complete(t.Context(), e.owner, "ses_x", "a"), session.ErrNotFound)
}

func TestACompletionMarksTheSessionDoneOnceTheTurnEnds(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))

	require.NoError(t, e.updater.Complete(t.Context(), e.owner, s.GetId(), "Fixed it"))
	run.emit(executor.ItemUpserted{Item: &hubloov1.Item{Id: "exec_text", Content: &hubloov1.Item_AgentText{
		AgentText: &hubloov1.AgentText{Text: "All done."},
	}}})
	e.frame(t, isItem)
	still, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, working, still.GetState(), "the agent still speaks")

	run.emit(executor.ItemUpserted{Item: &hubloov1.Item{Id: "exec_end", Content: &hubloov1.Item_TurnEnded{TurnEnded: &hubloov1.TurnEnded{}}}},
		executor.TurnEnded{}, executor.StateChanged{State: waiting})
	got := e.session(t, s.GetId(), inState(done))
	assert.Equal(t, "Fixed it", got.GetSummary())

	// The next turn opens the session again, and its summary speaks of an earlier one.
	run.emit(executor.StateChanged{State: working})
	reopened := e.session(t, s.GetId(), inState(working))
	assert.Empty(t, reopened.GetSummary())
	run.emit(executor.PermissionPending{Request: &hubloov1.PermissionRequest{RequestId: "per_1"}})
	e.session(t, s.GetId(), inState(waiting))
	run.emit(executor.PermissionResolved{Request: &hubloov1.PermissionRequest{RequestId: "per_1"}}, executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	run.emit(executor.TurnEnded{}, executor.StateChanged{State: waiting})
	e.session(t, s.GetId(), inState(waiting))
}

func TestACompletionAheadOfTheStartOfItsTurnStands(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)

	// The tool runs as the agent works, while the service may not have applied its start yet.
	require.NoError(t, e.updater.Complete(t.Context(), e.owner, s.GetId(), "Fixed it"))
	run.emit(executor.StateChanged{State: working}, executor.TurnEnded{}, executor.StateChanged{State: waiting})

	got := e.session(t, s.GetId(), inState(done))
	assert.Equal(t, "Fixed it", got.GetSummary())
}

func TestACompletionInATurnThatFailsLeavesTheSessionOpen(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	require.NoError(t, e.updater.Complete(t.Context(), e.owner, s.GetId(), "Fixed it"))

	run.emit(executor.TurnEnded{Error: true}, executor.StateChanged{State: waiting})

	e.session(t, s.GetId(), inState(waiting))
}

func TestASessionKeepsWorkingBetweenTheTurnsOfItsQueue(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	queued := &hubloov1.Item{Id: "exec_q", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_q", Text: "later", Queued: true,
	}}}
	marker := &hubloov1.Item{Id: "exec_m", Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "marker"}}}
	run.emit(executor.StateChanged{State: working}, executor.ItemUpserted{Item: queued})
	e.frame(t, isItem)

	run.emit(executor.TurnEnded{}, executor.StateChanged{State: waiting}, executor.ItemUpserted{Item: marker})
	e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetAgentText().GetText() == "marker" })
	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, working, got.GetState(), "a message still waits in the queue")

	// A question of the agent waits for the user, queue or not.
	run.emit(executor.PermissionPending{Request: &hubloov1.PermissionRequest{RequestId: "per_1"}})
	e.session(t, s.GetId(), inState(waiting))
	run.emit(executor.PermissionResolved{Request: &hubloov1.PermissionRequest{RequestId: "per_1"}}, executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))

	taken := proto.CloneOf(queued)
	taken.GetUserMessage().Queued = false
	run.emit(executor.ItemUpserted{Item: taken}, executor.TurnEnded{}, executor.StateChanged{State: waiting})
	e.session(t, s.GetId(), inState(waiting))
}

func TestArchiveEndsTheAgentAndSendBringsTheSessionBack(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))

	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: s.GetId(), CommandId: "cmd_a"}))
	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: s.GetId(), CommandId: "cmd_a"}))
	archived, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.True(t, archived.GetArchived())
	assert.False(t, archived.GetArchivedAutomatically(), "archived by the user")
	assert.Equal(t, waiting, archived.GetState())
	active, err := e.service.List(t.Context(), e.owner, &hubloov1.ListSessionsRequest{})
	require.NoError(t, err)
	assert.Empty(t, active.GetSessions())

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "back"}))
	e.exec.next(t)
	back, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.False(t, back.GetArchived())
	require.ErrorIs(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: "ses_x"}), session.ErrNotFound)
}

func TestUnarchiveBringsTheSessionBack(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: s.GetId()}))

	require.NoError(t, e.service.Unarchive(t.Context(), e.owner, &hubloov1.UnarchiveSessionRequest{SessionId: s.GetId()}))
	require.NoError(t, e.service.Unarchive(t.Context(), e.owner, &hubloov1.UnarchiveSessionRequest{SessionId: s.GetId()}))

	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.False(t, got.GetArchived())
}

func TestListPagesTheSessionsWithTheCursorOfTheStream(t *testing.T) {
	e := newEnv(t)
	for range 3 {
		_, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work})
		require.NoError(t, err)
		e.exec.next(t)
	}

	first, err := e.service.List(t.Context(), e.owner, &hubloov1.ListSessionsRequest{PageSize: 2})
	require.NoError(t, err)
	second, err := e.service.List(t.Context(), e.owner, &hubloov1.ListSessionsRequest{PageSize: 2, PageToken: first.GetNextPageToken()})
	require.NoError(t, err)

	assert.Len(t, first.GetSessions(), 2)
	assert.NotEmpty(t, first.GetNextPageToken())
	assert.Len(t, second.GetSessions(), 1)
	assert.Empty(t, second.GetNextPageToken())
	assert.Positive(t, first.GetCursor())
	for _, token := range []string{"!!", "bm9jb2xvbg", "YWJjOg", "MTI6"} {
		_, err := e.service.List(t.Context(), e.owner, &hubloov1.ListSessionsRequest{PageToken: token})
		require.ErrorIs(t, err, sessionservice.ErrInvalidArgument, token)
	}
}

func TestListItemsOfAnUnknownSessionIsNotFound(t *testing.T) {
	e := newEnv(t)

	_, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: "ses_x"})

	require.ErrorIs(t, err, session.ErrNotFound)
}

func TestALostAgentIsStartedAgainThenFailsWhenItKeepsGettingLost(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)

	for range sessionservice.MaxResumes {
		run.emit(executor.StateChanged{State: working})
		e.session(t, s.GetId(), inState(working))
		run.exit(executor.ExitLost)
		run = e.exec.next(t)
		notice := e.frame(t, isNotice).GetEvent().GetItem().GetNotice()
		assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_CONTINUED_AFTER_CRASH, notice.GetKind())
	}
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	run.vanish()

	got := e.session(t, s.GetId(), inState(failed))
	assert.Equal(t, sessionservice.MaxResumes+1, e.exec.count())
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_LOST, got.GetFailure().GetKind())
	assert.Equal(t, sessionservice.CodeAgentLost, got.GetFailure().GetCode())
}

func TestAFinishedTurnResetsTheResumes(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	for range sessionservice.MaxResumes + 1 {
		run.emit(executor.TurnEnded{})
		run.exit(executor.ExitLost)
		run = e.exec.next(t)
	}

	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.NotEqual(t, failed, got.GetState())
}

func TestAFailedAgentFailsItsSessionWithoutShowingItsError(t *testing.T) {
	var logs syncBuffer
	e := newEnvLogged(t, sqlitetest.Open(t), fakeMachine{}, zerolog.New(&logs))
	s, run := e.create(t)

	run.exitWith(executor.Exited{Reason: executor.ExitFailed, Error: "Native CLI binary not found"})

	notice := e.frame(t, isNotice).GetEvent().GetItem().GetNotice()
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_FAILED, notice.GetKind())
	assert.Equal(t, sessionservice.CodeAgentFailed, notice.GetCode())
	got := e.session(t, s.GetId(), inState(failed))
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_FAILED, got.GetFailure().GetKind())
	assert.NotContains(t, got.String(), "Native CLI")
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.NotContains(t, fmt.Sprint(items.GetItems()), "Native CLI")
	logged := logs.String()
	assert.Contains(t, logged, `"level":"warn"`)
	assert.Contains(t, logged, `"code":"AGENT_FAILED"`)
	assert.NotContains(t, logged, "Native CLI", "the error may quote the conversation: it is never logged")
}

// syncBuffer is a buffer the logger of the service and the test share.
type syncBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *syncBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *syncBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

func TestAnAgentThatEndsByItselfLeavesItsSessionWaiting(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working}, executor.PermissionPending{Request: &hubloov1.PermissionRequest{RequestId: "per_1"}})
	e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) > 0 })

	run.exit(executor.ExitDone)

	got := e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) == 0 })
	assert.Equal(t, waiting, got.GetState())
}

func TestResumeStartsAgainTheSessionsThatWereWorking(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	workingSession, run := before.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: working})
	before.session(t, workingSession.GetId(), inState(working))
	asking, other := before.create(t)
	other.emit(executor.StateChanged{State: waiting}, executor.PermissionPending{Request: &hubloov1.PermissionRequest{RequestId: "per_1"}})
	before.session(t, asking.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) > 0 })
	idle, last := before.create(t)
	last.emit(executor.StateChanged{State: waiting})
	before.session(t, idle.GetId(), inState(waiting))
	archived, _ := before.create(t)
	require.NoError(t, before.service.Archive(t.Context(), before.owner, &hubloov1.ArchiveSessionRequest{SessionId: archived.GetId()}))
	_, err := db.ExecContext(t.Context(), "UPDATE sessions SET state = ? WHERE id = ?", int32(working), archived.GetId())
	require.NoError(t, err)
	ctx, cancel := context.WithTimeout(t.Context(), waitFor)
	defer cancel()
	require.NoError(t, before.service.Shutdown(ctx))
	// The service stopped without a word to its sessions: as after a crash.
	require.ErrorIs(t, before.service.Send(t.Context(), before.owner, &hubloov1.SendMessageRequest{SessionId: idle.GetId(), Text: "x"}),
		sessionservice.ErrShuttingDown)
	stillWorking, err := before.service.Get(t.Context(), before.owner, workingSession.GetId())
	require.NoError(t, err)
	assert.Equal(t, working, stillWorking.GetState())
	_, err = db.ExecContext(t.Context(), "UPDATE sessions SET pending_permissions = x'070a057065725f31' WHERE id = ?", asking.GetId())
	require.NoError(t, err)

	after := newEnvWith(t, db, fakeMachine{})
	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)

	resumed := after.exec.next(t)
	assert.NotNil(t, resumed)
	assert.Equal(t, 1, after.exec.count())
	assert.Equal(t, "claude-1", after.exec.spec(0).Resume)
	got, err := after.service.Get(t.Context(), after.owner, workingSession.GetId())
	require.NoError(t, err)
	assert.Equal(t, hubloov1.SessionState_SESSION_STATE_INTERRUPTED, got.GetState())
	settled, err := after.service.Get(t.Context(), after.owner, archived.GetId())
	require.NoError(t, err)
	assert.Equal(t, waiting, settled.GetState())
	assert.NotNil(t, after.inspector.session(idle.GetId()), "the inspector follows the sessions not archived")
	assert.Nil(t, after.inspector.session(archived.GetId()))
	dropped, err := after.service.Get(t.Context(), after.owner, asking.GetId())
	require.NoError(t, err)
	assert.Empty(t, dropped.GetPendingPermissions())
	assert.Equal(t, waiting, dropped.GetState())
	items, err := after.service.ListItems(t.Context(), after.owner, &hubloov1.ListItemsRequest{SessionId: asking.GetId()})
	require.NoError(t, err)
	notice := items.GetItems()[len(items.GetItems())-1].GetNotice()
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_QUESTION_LOST, notice.GetKind(), "the user learns the question is lost")
}

func TestAQuestionTheServiceStopsOnIsKeptForResumeToSayItIsLost(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	question := &hubloov1.PermissionRequest{RequestId: "per_1"}
	run.emit(executor.StateChanged{State: working}, executor.PermissionPending{Request: question})
	before.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) > 0 })
	run.mu.Lock()
	run.stopHangs = true
	run.mu.Unlock()
	ctx, cancel := context.WithTimeout(t.Context(), waitFor)
	defer cancel()
	stopped := make(chan error, 1)
	go func() { stopped <- before.service.Shutdown(ctx) }()

	// The agent drops its question as it stops with the service, as the executors do.
	require.Eventually(t, func() bool {
		run.mu.Lock()
		defer run.mu.Unlock()
		return run.stops > 0
	}, waitFor, time.Millisecond)
	run.emit(executor.PermissionResolved{Request: question})
	run.exit(executor.ExitStopped)
	require.NoError(t, <-stopped)
	kept, err := before.service.Get(t.Context(), before.owner, s.GetId())
	require.NoError(t, err)
	assert.Len(t, kept.GetPendingPermissions(), 1)

	after := newEnvWith(t, db, fakeMachine{})
	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)

	got, err := after.service.Get(t.Context(), after.owner, s.GetId())
	require.NoError(t, err)
	assert.Empty(t, got.GetPendingPermissions())
	assert.Equal(t, waiting, got.GetState())
	items, err := after.service.ListItems(t.Context(), after.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	last := items.GetItems()[len(items.GetItems())-1]
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_QUESTION_LOST, last.GetNotice().GetKind())
	assert.Zero(t, after.exec.count(), "a session waiting for the user is not started again")
}

func TestTheMessagesQueuedBehindALostQuestionGoToTheAgentStartedAgain(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	question := &hubloov1.PermissionRequest{RequestId: "per_1"}
	queued := &hubloov1.Item{Id: "exec_q", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_q", Text: "later", Queued: true,
	}}}
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: working},
		executor.PermissionPending{Request: question}, executor.ItemUpserted{Item: queued})
	stored := before.frame(t, isItem).GetEvent().GetItem()
	before.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) > 0 })
	run.mu.Lock()
	run.stopHangs = true
	run.mu.Unlock()
	ctx, cancel := context.WithTimeout(t.Context(), waitFor)
	defer cancel()
	stopped := make(chan error, 1)
	go func() { stopped <- before.service.Shutdown(ctx) }()
	require.Eventually(t, func() bool {
		run.mu.Lock()
		defer run.mu.Unlock()
		return run.stops > 0
	}, waitFor, time.Millisecond)
	run.emit(executor.PermissionResolved{Request: question})
	run.exit(executor.ExitStopped)
	require.NoError(t, <-stopped)

	after := newEnvWith(t, db, fakeMachine{})
	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)

	again := after.exec.next(t)
	assert.Equal(t, "claude-1", after.exec.spec(0).Resume)
	require.Eventually(t, func() bool { return len(again.messages()) == 1 }, waitFor, time.Millisecond)
	assert.Equal(t, []sent{{id: "msg_q", text: "later", again: true}}, again.messages())
	got, err := after.service.Get(t.Context(), after.owner, s.GetId())
	require.NoError(t, err)
	assert.Empty(t, got.GetPendingPermissions())
	items, err := after.service.ListItems(t.Context(), after.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	var notices []hubloov1.NoticeKind
	for _, it := range items.GetItems() {
		if it.GetId() == stored.GetId() {
			assert.Nil(t, it.GetContent(), "the queued item of the agent that stopped is withdrawn")
		}
		if n := it.GetNotice(); n != nil {
			notices = append(notices, n.GetKind())
		}
	}
	assert.Equal(t, []hubloov1.NoticeKind{hubloov1.NoticeKind_NOTICE_KIND_QUESTION_LOST}, notices)
}

func TestTheMessagesQueuedBehindALostQuestionAreKeptWhenTheAgentCannotStart(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	queued := &hubloov1.Item{Id: "exec_q", Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: "msg_q", Text: "later", Queued: true,
	}}}
	run.emit(executor.StateChanged{State: working},
		executor.PermissionPending{Request: &hubloov1.PermissionRequest{RequestId: "per_1"}}, executor.ItemUpserted{Item: queued})
	before.frame(t, isItem)
	before.session(t, s.GetId(), func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) > 0 })
	ctx, cancel := context.WithTimeout(t.Context(), waitFor)
	defer cancel()
	require.NoError(t, before.service.Shutdown(ctx))
	_, err := db.ExecContext(t.Context(), "UPDATE sessions SET pending_permissions = x'070a057065725f31' WHERE id = ?", s.GetId())
	require.NoError(t, err)

	after := newEnvWith(t, db, fakeMachine{})
	after.exec.failStarts(errBoom)
	require.NoError(t, after.service.Resume(t.Context()))
	sessionservice.WaitResumed(after.service)

	items, err := after.service.ListItems(t.Context(), after.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	last := items.GetItems()[len(items.GetItems())-1]
	assert.Equal(t, "later", last.GetUserMessage().GetText(), "the user keeps the message the agent never got")
	assert.False(t, last.GetUserMessage().GetQueued())
}

func TestResumeFailsWhenTheUsersCannotBeListed(t *testing.T) {
	db := sqlitetest.Open(t)
	e := newEnvWith(t, db, fakeMachine{})
	require.NoError(t, db.Close())

	require.Error(t, e.service.Resume(t.Context()))
}

func TestShutdownGivesUpWithItsContext(t *testing.T) {
	e := newEnv(t)
	_, run := e.create(t)
	run.mu.Lock()
	run.stopErr = errBoom
	run.mu.Unlock()
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Millisecond)
	defer cancel()

	err := e.service.Shutdown(ctx)

	require.ErrorIs(t, err, errBoom)
	require.ErrorIs(t, err, context.DeadlineExceeded)
	run.mu.Lock()
	run.stopErr = nil
	run.mu.Unlock()
	run.exit(executor.ExitStopped)
}

func TestModuleProvidesTheServiceTheUpdaterAndTheCards(t *testing.T) {
	db := sqlitetest.Open(t)
	var (
		svc     sessionservice.SessionService
		updater builtin.SessionUpdater
		cards   card.Cards
	)
	fxtest.New(t,
		fx.Supply(db, zerolog.Nop(), datadir.Lock{Dir: t.TempDir()}),
		fx.Provide(
			func() store.Store { return storesqlite.New(db, zerolog.Nop()) },
			func() session.SessionRepository { return sessionsqlite.New(db) },
			itemsqlite.New, usersqlite.New, menusqlite.New,
			func() executor.Registry { return executor.NewRegistry(nil) },
			func() machine.MachineService { return fakeMachine{} },
			func() serverkey.Opener { return serverkeymocks.NewOpener(t) },
			func() history.Watcher { return &fakeWatcher{live: map[string]bool{}} },
			func() inspector.Inspector { return newFakeInspector() },
			func() project.Tracker { return newFakeTracker() },
			func() importer.Claims { return &fakeClaims{} },
			func() worksite.Sites { return newFakeSites() },
			func() sessionservice.Tasks { return &fakeTasks{} },
			func() sessionservice.TaskFolders { return &fakeTaskFolders{} },
			func() workspace.GitRepository { return workspacemocks.NewGitRepository(t) },
		),
		memory.Module,
		card.Module,
		sessionservice.Module,
		fx.Populate(&svc, &updater, &cards),
	).RequireStart().RequireStop()

	assert.NotNil(t, svc)
	assert.NotNil(t, updater)
	assert.NotNil(t, cards)
}
