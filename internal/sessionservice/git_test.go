package sessionservice_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/project"
)

func TestASessionComesWithItsLastGitState(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	before, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)

	e.tracker.send(project.Update{UserID: e.owner, SessionID: s.GetId(), Git: &hubloov1.GitState{SessionId: s.GetId(), Branch: "fix"}})

	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	listed, err := e.service.List(t.Context(), e.owner, &hubloov1.ListSessionsRequest{})
	require.NoError(t, err)
	assert.Nil(t, before.GetGit(), "none before the tracker read it")
	assert.Equal(t, "fix", got.GetGit().GetBranch())
	assert.Equal(t, "fix", listed.GetSessions()[0].GetGit().GetBranch())
	_, observed, untracked := e.tracker.seen()
	assert.Empty(t, observed, "the service only reads the tracker")
	assert.Empty(t, untracked)
	assert.Empty(t, e.tracker.folder(s.GetId()))
}

func TestTheGitStateOfASessionCarriesThePullRequestOfItsBranch(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	pr := &hubloov1.PullRequest{
		Number: 7, State: hubloov1.PullRequestState_PULL_REQUEST_STATE_OPEN,
		Checks: hubloov1.ChecksState_CHECKS_STATE_FAILED,
	}
	e.inspector.setPullRequest(s.GetId(), pr)

	e.tracker.send(project.Update{UserID: e.owner, SessionID: s.GetId(), Git: &hubloov1.GitState{SessionId: s.GetId(), Branch: "fix"}})

	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.True(t, proto.Equal(pr, got.GetGit().GetPullRequest()))
	again, _ := e.tracker.State(e.owner, s.GetId())
	assert.Nil(t, again.GetPullRequest(), "the state of the tracker is left as it is")
}
