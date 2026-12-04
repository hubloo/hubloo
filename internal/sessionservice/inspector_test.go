package sessionservice_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/sessionservice"
)

func TestTheInspectorFollowsASessionWithItsCredentials(t *testing.T) {
	e := newEnv(t)

	s, err := e.service.Create(identity.WithLocal(t.Context()), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Settings: &hubloov1.SessionSettings{Credentials: map[string]string{"github": "gho_secret"}},
	})
	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)
	e.exec.next(t)

	followed := e.inspector.session(s.GetId())
	require.NotNil(t, followed)
	assert.Equal(t, work, followed.GetCwd())
	assert.Equal(t, "gho_secret", followed.GetSettings().GetCredentials()["github"],
		"the inspector reads the pull request with the credential of the session")
}

func TestTheInspectorIsGivenWhatTheAgentReports(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	tasks := executor.Tasks{Tasks: []executor.Task{{ID: "1", Subject: "Fix the login", Status: "pending"}}}
	usage := executor.Usage{ContextTokens: 10, ContextWindow: 100}

	run.emit(tasks, usage, executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))

	assert.Subset(t, e.inspector.given(), []executor.Update{tasks, usage, executor.StateChanged{State: working}})
}

func TestArchivingStopsTheInspectorAndUnarchivingFollowsAgain(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)

	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: s.GetId()}))
	archived := e.inspector.session(s.GetId())
	require.NoError(t, e.service.Unarchive(t.Context(), e.owner, &hubloov1.UnarchiveSessionRequest{SessionId: s.GetId()}))

	assert.Nil(t, archived)
	assert.NotNil(t, e.inspector.session(s.GetId()))
	require.Error(t, e.service.Unarchive(t.Context(), e.owner, &hubloov1.UnarchiveSessionRequest{SessionId: "ses_x"}))
}

func TestASessionWhosePullRequestMergedIsArchived(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))

	e.inspector.merge(e.owner, s.GetId())

	got := e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return s.GetArchived() })
	assert.Equal(t, waiting, got.GetState(), "an archived session runs no agent")
	assert.True(t, got.GetArchivedAutomatically(), "archived by the service, not the user")
	assert.Nil(t, e.inspector.session(s.GetId()))
	e.inspector.merge(e.owner, "ses_gone")

	require.NoError(t, e.service.Unarchive(t.Context(), e.owner, &hubloov1.UnarchiveSessionRequest{SessionId: s.GetId()}))
	back, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.False(t, back.GetArchived())
	assert.False(t, back.GetArchivedAutomatically(), "a session not archived is archived by no one")
}

func TestASessionTheUserArchivedStaysArchivedByThemOnceItsPullRequestMerges(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: s.GetId()}))

	e.inspector.merge(e.owner, s.GetId())

	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.True(t, got.GetArchived())
	assert.False(t, got.GetArchivedAutomatically())
}

func TestAMessageBringsBackASessionArchivedOnMerge(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: waiting})
	e.inspector.merge(e.owner, s.GetId())
	e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return s.GetArchivedAutomatically() })

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "back"}))
	e.exec.next(t)

	back, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.False(t, back.GetArchived())
	assert.False(t, back.GetArchivedAutomatically())
}

func TestAFolderTheInspectorCannotFollowStillStartsTheAgent(t *testing.T) {
	e := newEnv(t)
	e.inspector.followErr = errBoom

	s, run := e.create(t)

	assert.NotNil(t, run)
	assert.NotNil(t, e.inspector.session(s.GetId()))
}

func TestTheInspectorFollowsADuplicateAndAForkBeforeTheirAgentStarts(t *testing.T) {
	e := newEnv(t)
	s, err := e.service.Create(identity.WithLocal(t.Context()), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Settings: &hubloov1.SessionSettings{Credentials: map[string]string{"github": "gho_secret"}},
	})
	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)
	e.exec.next(t)
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))

	duplicate, err := e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	forked, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.NoError(t, err)

	assert.Equal(t, 1, e.exec.count(), "neither starts an agent")
	for _, id := range []string{duplicate.GetId(), forked.GetSession().GetId()} {
		followed := e.inspector.session(id)
		require.NotNil(t, followed, "the inspector follows %s", id)
		assert.Equal(t, work, followed.GetCwd())
		assert.Equal(t, "gho_secret", followed.GetSettings().GetCredentials()["github"])
	}
}
