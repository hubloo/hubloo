package sessionservice_test

import (
	"context"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/worksite"
)

// fakeTaskFolders gives the sessions of the tasks what a test sets; nothing otherwise.
type fakeTaskFolders struct {
	mu sync.Mutex
	// place answers Place; the task has no site of its own when nil.
	place func(sess *hubloov1.Session, req worksite.Request) (worksite.Placed, bool, error)
	// additional are the other folders of every session, or err why they cannot be told.
	additional sessionservice.OtherFolders
	err        error
}

func (f *fakeTaskFolders) Place(_ context.Context, _ string, sess *hubloov1.Session, req worksite.Request) (worksite.Placed, bool, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.place == nil {
		return worksite.Placed{}, false, nil
	}
	return f.place(sess, req)
}

func (f *fakeTaskFolders) Additional(context.Context, string, *hubloov1.Session) (sessionservice.OtherFolders, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.additional, f.err
}

// opening is a session to open for the task tsk_1, as the one that drives its execution.
func opening(commandID string) sessionservice.TaskSession {
	return sessionservice.TaskSession{
		CommandID: commandID, TaskID: "tsk_1", Role: orchestrator, Title: "Orchestrator", Cwd: work,
		Settings: &hubloov1.SessionSettings{Model: "opus", Env: map[string]string{"ANTHROPIC_API_KEY": "sk-secret"}, ArchiveOnMerge: true},
	}
}

// open opens a session for a task, once its site is prepared.
func (e *env) open(t *testing.T, o sessionservice.TaskSession) *hubloov1.Session {
	t.Helper()
	s, err := e.service.OpenForTask(identity.WithLocal(t.Context()), e.owner, o)
	require.NoError(t, err)
	require.NoError(t, e.service.WaitPlaced(t.Context(), s.GetId()))
	return s
}

// tell gives a session a message of the service, and returns the run that got it.
func (e *env) tell(t *testing.T, sessionID, messageID, text string) *fakeRun {
	t.Helper()
	require.NoError(t, e.service.Tell(t.Context(), e.owner, sessionID, &hubloov1.UserMessage{
		ClientMessageId: messageID, Text: text, Sender: &hubloov1.MessageSender{Name: "Hubloo"},
	}))
	return e.exec.next(t)
}

func TestASessionOpenedForATaskWaitsForItsFirstMessage(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	e.taskFolders.additional = sessionservice.OtherFolders{Works: []string{"/envs/app"}}

	s := e.open(t, opening("exe_1"))

	assert.Equal(t, "Orchestrator", s.GetTitle())
	assert.Equal(t, "tsk_1", s.GetTaskId())
	assert.Equal(t, orchestrator, s.GetTaskRole())
	assert.Equal(t, hubloov1.SessionState_SESSION_STATE_STARTING, s.GetState())
	assert.Equal(t, 0, e.exec.count(), "no agent starts before it has something to do")
	linked, _ := e.tasks.told()
	assert.Equal(t, []string{"tsk_1"}, linked)

	run := e.tell(t, s.GetId(), "msg_1", "Start.")

	spec := e.exec.spec(0)
	assert.Equal(t, "env-"+s.GetId(), spec.Worksite.Name)
	assert.Equal(t, []string{"/envs/app"}, spec.AdditionalDirectories)
	assert.Empty(t, spec.ReadOnlyDirectories)
	assert.Equal(t, "sk-secret", spec.Settings.GetEnv()["ANTHROPIC_API_KEY"])
	run.mu.Lock()
	require.Len(t, run.sends, 1)
	assert.Equal(t, "Start.", run.sends[0].text)
	run.mu.Unlock()
	_, answered := e.tasks.told()
	assert.Empty(t, answered, "a message of the service answers no question of the agent")
	require.NoError(t, e.service.Tell(t.Context(), e.owner, s.GetId(), &hubloov1.UserMessage{ClientMessageId: "msg_1", Text: "Start."}))
	run.mu.Lock()
	defer run.mu.Unlock()
	assert.Len(t, run.sends, 1, "a message told again is given once")
}

func TestTheConversationSaysWhoWroteAMessageThatIsNotOfTheUser(t *testing.T) {
	e := newEnv(t)
	s := e.open(t, opening("exe_1"))
	run := e.tell(t, s.GetId(), "msg_1", "Start.")

	run.updates <- executor.ItemUpserted{Item: &hubloov1.Item{Id: "itm_a", Content: &hubloov1.Item_UserMessage{
		UserMessage: &hubloov1.UserMessage{ClientMessageId: "msg_1", Text: "Start.", Queued: true},
	}}}

	kept := e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetUserMessage() != nil })
	assert.Equal(t, "Hubloo", kept.GetEvent().GetItem().GetUserMessage().GetSender().GetName())

	// The agent dies with the message in its queue: the next one is given it, still signed.
	run.updates <- executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_WORKING}
	run.exit(executor.ExitLost)
	next := e.exec.next(t)
	require.Eventually(t, func() bool {
		return slices.ContainsFunc(next.messages(), func(m sent) bool { return m.id == "msg_1" })
	}, waitFor, time.Millisecond)
	next.updates <- executor.ItemUpserted{Item: &hubloov1.Item{Id: "itm_b", Content: &hubloov1.Item_UserMessage{
		UserMessage: &hubloov1.UserMessage{ClientMessageId: "msg_1", Text: "Start."},
	}}}
	kept = e.frame(t, func(f *hubloov1.ServerFrame) bool {
		m := f.GetEvent().GetItem().GetUserMessage()
		return m != nil && !m.GetQueued()
	})
	assert.Equal(t, "Hubloo", kept.GetEvent().GetItem().GetUserMessage().GetSender().GetName())
}

func TestASessionOpenedAgainForATaskIsTheSame(t *testing.T) {
	e := newEnv(t)
	first := e.open(t, opening("exe_1"))

	assert.Equal(t, first.GetId(), e.open(t, opening("exe_1")).GetId())

	require.NoError(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: first.GetId()}))
	again := e.open(t, opening("exe_1"))
	assert.NotEqual(t, first.GetId(), again.GetId(), "one the user deleted is opened anew")
	assert.Equal(t, again.GetId(), e.open(t, opening("exe_1")).GetId())
}

func TestASessionOpenedFromAnotherTakesItsSettings(t *testing.T) {
	e := newEnv(t)
	driver := e.open(t, opening("exe_1"))

	s := e.open(t, sessionservice.TaskSession{
		CommandID: "exe_1 tsk_2", TaskID: "tsk_2", Role: worker, Title: "Routes", Cwd: work, From: driver.GetId(),
	})

	stored, err := e.sessions.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	source, err := e.sessions.Get(t.Context(), e.owner, driver.GetId())
	require.NoError(t, err)
	assert.True(t, proto.Equal(source.GetSettings(), stored.GetSettings()))
	assert.Equal(t, "sk-secret", stored.GetSettings().GetEnv()["ANTHROPIC_API_KEY"])
}

func TestASessionThatCannotBeOpenedForATaskIsRefused(t *testing.T) {
	e := newEnv(t)
	for name, c := range map[string]struct {
		change func(o *sessionservice.TaskSession)
		want   error
	}{
		"no folder":              {func(o *sessionservice.TaskSession) { o.Cwd = "" }, sessionservice.ErrInvalidArgument},
		"a folder that is gone":  {func(o *sessionservice.TaskSession) { o.Cwd = filepath.Join(work, "gone-for-good") }, sessionservice.ErrInvalidArgument},
		"settings of no session": {func(o *sessionservice.TaskSession) { o.From = "ses_gone" }, session.ErrNotFound},
		"an unknown effort": {
			func(o *sessionservice.TaskSession) { o.Settings = &hubloov1.SessionSettings{Effort: "huge"} }, sessionservice.ErrInvalidArgument,
		},
		"a task that is gone": {func(o *sessionservice.TaskSession) { o.TaskID = "tsk_gone" }, errNoTask},
	} {
		o := opening("exe_1")
		c.change(&o)
		_, err := e.service.OpenForTask(identity.WithLocal(t.Context()), e.owner, o)
		require.ErrorIs(t, err, c.want, name)
	}
	_, err := e.service.OpenForTask(t.Context(), e.owner, opening("exe_1"))
	require.ErrorIs(t, err, sessionservice.ErrInvalidArgument, "secrets in clear come from the socket alone")
	e.exec.mu.Lock()
	e.exec.newIDErr = errBoom
	e.exec.mu.Unlock()
	_, err = e.service.OpenForTask(identity.WithLocal(t.Context()), e.owner, opening("exe_1"))
	require.ErrorIs(t, err, errBoom)
	listed, err := e.sessions.List(t.Context(), e.owner, true)
	require.NoError(t, err)
	assert.Empty(t, listed)
	long := string(make([]byte, sessionservice.MaxText+1))
	require.ErrorIs(t, e.service.Tell(t.Context(), e.owner, "ses_1", &hubloov1.UserMessage{Text: long}), sessionservice.ErrInvalidArgument)
}

// touches sets the folders of the user every session reads besides its own.
func (f *fakeTaskFolders) touches(dirs ...string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.additional = sessionservice.OtherFolders{Reads: dirs}
}

func TestAChatAtRestStartsAgainWithTheFoldersItsTaskTouchesSince(t *testing.T) {
	e := newEnv(t)
	e.taskFolders.touches("/work/app")
	s, run, spec := e.chatOf(t, "tsk_1", chat)
	require.Equal(t, []string{"/work/app"}, spec.ReadOnlyDirectories)
	require.Empty(t, spec.AdditionalDirectories, "it never works in them")
	says := func(messageID string) {
		t.Helper()
		require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
			SessionId: s.GetId(), ClientMessageId: messageID, Text: "go on",
		}))
	}
	took := func(messageID string) executor.ItemUpserted {
		return executor.ItemUpserted{Item: &hubloov1.Item{Id: "exec_" + messageID, Content: &hubloov1.Item_UserMessage{
			UserMessage: &hubloov1.UserMessage{ClientMessageId: messageID, Text: "go on"},
		}}}
	}
	rests := func(messageID string) {
		t.Helper()
		before := e.inspector.applied()
		run.emit(executor.StateChanged{State: working}, took(messageID), executor.StateChanged{State: waiting}, executor.Usage{})
		// The inspector is given an update once those before it are kept.
		require.Eventually(t, func() bool { return e.inspector.applied() == before+4 }, waitFor, time.Millisecond)
	}

	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: working}, took(""))
	e.session(t, s.GetId(), inState(working))
	e.taskFolders.touches("/work/app", "/work/site")
	says("msg_work")
	assert.Equal(t, 1, e.exec.count(), "an agent at work is never interrupted for a folder")
	rests("msg_work")

	e.inspector.mu.Lock()
	e.inspector.behind = true
	e.inspector.mu.Unlock()
	says("msg_behind")
	assert.Equal(t, 1, e.exec.count(), "nor is its work in the background")
	rests("msg_behind")
	e.inspector.mu.Lock()
	e.inspector.behind = false
	e.inspector.mu.Unlock()

	for messageID, dirs := range map[string][]string{"msg_none": nil, "msg_same": {"/work/app"}} {
		e.taskFolders.touches(dirs...)
		says(messageID)
		assert.Equal(t, 1, e.exec.count(), "a folder that is gone starts nothing again")
		rests(messageID)
	}

	e.taskFolders.touches("/work/app", "/work/site")
	says("msg_more")

	again := e.exec.next(t)
	assert.Equal(t, []string{"/work/app", "/work/site"}, e.exec.spec(1).ReadOnlyDirectories)
	assert.Equal(t, "claude-1", e.exec.spec(1).Resume)
	require.Len(t, again.messages(), 1)
	assert.Equal(t, "msg_more", again.messages()[0].id, "the message goes to the agent started again")
	says("msg_quick")
	assert.Equal(t, 2, e.exec.count())
}

func TestTheDriverAtRestStartsAgainWithTheSiteOfAnotherProject(t *testing.T) {
	e := newEnv(t)
	s := e.open(t, opening("exe_1"))
	run := e.tell(t, s.GetId(), "msg_1", "Start.")
	before := e.inspector.applied()
	run.emit(executor.ItemUpserted{Item: helloItem()}, executor.StateChanged{State: waiting}, executor.Usage{})
	require.Eventually(t, func() bool { return e.inspector.applied() == before+3 }, waitFor, time.Millisecond)
	e.taskFolders.mu.Lock()
	e.taskFolders.additional = sessionservice.OtherFolders{Works: []string{"/envs/app"}}
	e.taskFolders.mu.Unlock()

	e.tell(t, s.GetId(), "msg_2", "Go on.")

	assert.Equal(t, []string{"/envs/app"}, e.exec.spec(1).AdditionalDirectories)
}

func TestTheTaskOfASessionGivesItsSite(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	e.taskFolders.place = func(sess *hubloov1.Session, req worksite.Request) (worksite.Placed, bool, error) {
		assert.Equal(t, sess.GetId(), req.Name)
		return worksite.Placed{Site: worksite.Site{Provider: "colony", Name: "branched", Dir: "/envs/branched"}}, true, nil
	}

	s := e.open(t, opening("exe_1"))

	stored, err := e.sessions.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, "branched", stored.GetWorksite().GetName())
	opened, _, _ := sites.calls()
	assert.Empty(t, opened)
	e.create(t)
	opened, _, _ = sites.calls()
	assert.Len(t, opened, 1, "an ordinary session is placed by the providers")
}

func TestASiteItsTaskCannotGiveIsAskedAgain(t *testing.T) {
	e := newEnv(t)
	e.taskFolders.err = errBoom
	failed := false
	e.taskFolders.place = func(_ *hubloov1.Session, req worksite.Request) (worksite.Placed, bool, error) {
		if !failed {
			failed = true
			return worksite.Placed{}, true, errBoom
		}
		return worksite.Placed{Site: worksite.Site{Dir: req.Folder, Instructions: "Mind the others."}}, true, nil
	}

	s := e.open(t, opening("exe_1"))
	e.tell(t, s.GetId(), "msg_1", "Start.")

	assert.Equal(t, "Mind the others.", e.exec.spec(0).SystemPromptAppend)
	assert.Empty(t, e.exec.spec(0).AdditionalDirectories, "folders that cannot be told keep no agent from starting")
}

func TestASessionOpenedForATaskIsStoppedBeforeItStarts(t *testing.T) {
	sites := newFakeSites()
	sites.openGate, sites.opening = make(chan struct{}), make(chan struct{}, 1)
	e := newEnvWithSites(t, sites)
	s, err := e.service.OpenForTask(identity.WithLocal(t.Context()), e.owner, opening("exe_1"))
	require.NoError(t, err)
	<-sites.opening

	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))

	e.session(t, s.GetId(), inState(hubloov1.SessionState_SESSION_STATE_WAITING))
	assert.Equal(t, 0, e.exec.count())
	close(sites.openGate)
	require.NoError(t, e.service.Shutdown(t.Context()))
	late, err := e.service.OpenForTask(identity.WithLocal(t.Context()), e.owner, opening("exe_2"))
	require.NoError(t, err)
	assert.Equal(t, hubloov1.SessionState_SESSION_STATE_STARTING, late.GetState(), "its site is prepared once the service is back")
}

func TestASiteARestartCutShortIsWaitedFor(t *testing.T) {
	db := sqlitetest.Open(t)
	hangs := newFakeSites()
	hangs.openGate, hangs.opening = make(chan struct{}), make(chan struct{}, 1)
	before := newEnvOn(t, db, fakeMachine{}, zerolog.Nop(), hangs)
	s, err := before.service.OpenForTask(identity.WithLocal(t.Context()), before.owner, opening("exe_1"))
	require.NoError(t, err)
	<-hangs.opening
	stopBefore(t, before)
	sites := inColony(t)
	sites.openGate, sites.opening = make(chan struct{}), make(chan struct{}, 1)
	after := newEnvOn(t, db, fakeMachine{}, zerolog.Nop(), sites)
	require.NoError(t, after.service.Resume(t.Context()))
	<-sites.opening

	placed := make(chan error, 1)
	go func() { placed <- after.service.WaitPlaced(t.Context(), s.GetId()) }()

	select {
	case err := <-placed:
		t.Fatalf("its site is not prepared yet: %v", err)
	case <-time.After(50 * time.Millisecond):
	}
	close(sites.openGate)
	require.NoError(t, <-placed)
	stored, err := after.sessions.Get(t.Context(), after.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, "env-"+s.GetId(), stored.GetWorksite().GetName())
}

func TestTheSessionsOfAnExecutionAreNotArchivedOnMerge(t *testing.T) {
	e := newEnv(t)
	driver := e.open(t, opening("exe_1"))
	ordinary, _ := e.create(t)

	e.inspector.merge(e.owner, driver.GetId())
	e.inspector.merge(e.owner, ordinary.GetId())

	e.session(t, ordinary.GetId(), func(s *hubloov1.Session) bool { return s.GetArchived() })
	got, err := e.service.Get(t.Context(), e.owner, driver.GetId())
	require.NoError(t, err)
	assert.False(t, got.GetArchived())

	require.NoError(t, e.service.ArchiveAutomatically(t.Context(), e.owner, driver.GetId()))
	got, err = e.service.Get(t.Context(), e.owner, driver.GetId())
	require.NoError(t, err)
	assert.True(t, got.GetArchived())
	assert.True(t, got.GetArchivedAutomatically())
}

func TestAWorksiteAnotherSessionHoldsStaysUntilTheLastLeaves(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	e.taskFolders.place = func(*hubloov1.Session, worksite.Request) (worksite.Placed, bool, error) {
		return worksite.Placed{Site: worksite.Site{Provider: "colony", Name: "task", Dir: work, Branch: "colony/task"}}, true, nil
	}
	first, second, third := e.open(t, opening("exe_1")), e.open(t, opening("exe_2")), e.open(t, opening("exe_3"))

	require.NoError(t, e.service.ArchiveAutomatically(t.Context(), e.owner, first.GetId()))
	e.session(t, first.GetId(), func(s *hubloov1.Session) bool { return s.GetWorksite().GetReleased() })
	require.NoError(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: second.GetId()}))
	sessionservice.WaitBehind(e.service)
	_, _, released := sites.calls()
	assert.Empty(t, released)

	require.NoError(t, e.service.ArchiveAutomatically(t.Context(), e.owner, third.GetId()))
	e.session(t, third.GetId(), func(s *hubloov1.Session) bool { return s.GetWorksite().GetReleased() })
	_, _, released = sites.calls()
	require.Len(t, released, 1)
	assert.Equal(t, "task", released[0].Name)
}

func TestTheSiteOfAnotherProjectStaysWithTheSessionThatDrives(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	e.taskFolders.additional = sessionservice.OtherFolders{Works: []string{"/envs/app"}}
	e.taskFolders.place = func(sess *hubloov1.Session, _ worksite.Request) (worksite.Placed, bool, error) {
		name := "api"
		if sess.GetTaskRole() == reviewer {
			name = "app"
		}
		return worksite.Placed{Site: worksite.Site{Provider: "colony", Name: name, Dir: "/envs/" + name}}, true, nil
	}
	driver := e.open(t, opening("exe_1"))
	review := func(commandID string) string {
		return e.open(t, sessionservice.TaskSession{CommandID: commandID, TaskID: "tsk_1", Role: reviewer, Cwd: work, From: driver.GetId()}).GetId()
	}
	first, second := review("exe_1 1"), review("exe_1 2")

	for _, sessionID := range []string{first, second} {
		require.NoError(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: sessionID}))
		sessionservice.WaitBehind(e.service)
	}
	_, _, released := sites.calls()
	assert.Empty(t, released, "the orchestrator still gathers work there")

	last := review("exe_1 3")
	require.NoError(t, e.service.ArchiveAutomatically(t.Context(), e.owner, driver.GetId()))
	require.NoError(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: last}))
	require.Eventually(t, func() bool { _, _, released = sites.calls(); return len(released) == 2 }, waitFor, time.Millisecond)
}
