package project_test

import (
	"context"
	"fmt"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/project/mocks"
	projectsqlite "github.com/hubloo/hubloo/internal/project/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/internal/workspace"
)

const (
	api     = "/work/api"
	apiFeat = "/work/api-feat"
)

func apiState() workspace.State {
	return workspace.State{
		IsRepo: true, Root: api, GitDir: api + "/.git", CommonDir: api + "/.git", Branch: "feat",
		Head: "abc1234", Upstream: "origin/feat", Ahead: 2, Behind: 1, Added: 10, Removed: 3,
		DefaultBranch: "main", Remote: "github.com/hubloo/api",
	}
}

func worktreeState() workspace.State {
	st := apiState()
	st.Root, st.GitDir, st.Worktree, st.Branch = apiFeat, api+"/.git/worktrees/api-feat", "api-feat", "fix"
	return st
}

var firstCommit = workspace.Commit{SHA: "abc1234def", ShortSHA: "abc1234", Subject: "add the login", Time: time.Unix(1_800_000_000, 0)}

type harness struct {
	repo     *fakeRepo
	watcher  *fakeWatcher
	clock    *fakeClock
	projects project.ProjectRepository
	owner    string
	tracker  project.Tracker
	updates  chan project.Update
}

// newHarness returns a Tracker over fakes of git, keeping its projects in a database, or in
// projects when given.
func newHarness(t *testing.T, projects project.ProjectRepository) *harness {
	t.Helper()
	h := &harness{repo: newFakeRepo(), watcher: newFakeWatcher(), clock: &fakeClock{}, updates: make(chan project.Update, 16)}
	h.owner = "usr_1"
	if projects == nil {
		db := sqlitetest.Open(t)
		owner, err := usersqlite.New(db).EnsureDefault(t.Context())
		require.NoError(t, err)
		projects, h.owner = projectsqlite.New(db), owner.ID
	}
	h.projects = projects
	h.repo.set(api, apiState())
	h.repo.set(apiFeat, worktreeState())
	h.repo.setCommits([]workspace.Commit{firstCommit})
	h.tracker = project.NewTrackerWithOptions(h.repo, h.watcher, projects, zerolog.Nop(), project.TrackerOptions{Clock: h.clock})
	t.Cleanup(func() { require.NoError(t, h.tracker.Close()) })
	h.tracker.Subscribe(func(u project.Update) { h.updates <- u })
	return h
}

func equal(t *testing.T, want, got proto.Message) {
	t.Helper()
	assert.True(t, proto.Equal(want, got), "want %v\ngot  %v", want, got)
}

func (h *harness) track(t *testing.T, sessionID, folder string) {
	t.Helper()
	require.NoError(t, h.tracker.Track(t.Context(), h.owner, sessionID, folder))
}

func (h *harness) next(t *testing.T) project.Update {
	t.Helper()
	select {
	case u := <-h.updates:
		return u
	case <-time.After(10 * time.Second):
		t.Fatal("no update")
		return project.Update{}
	}
}

func TestTrackSendsTheFirstStateWithItsProject(t *testing.T) {
	h := newHarness(t, nil)

	h.track(t, "ses_1", api)
	u := h.next(t)

	assert.Equal(t, h.owner, u.UserID)
	assert.Equal(t, "ses_1", u.SessionID)
	require.NotNil(t, u.Project)
	assert.Equal(t, "api", u.Project.GetName())
	assert.Equal(t, "github.com/hubloo/api", u.Project.GetRemote())
	assert.Equal(t, api, u.Project.GetFolder())
	stored, err := h.projects.Get(t.Context(), h.owner, u.Project.GetId())
	require.NoError(t, err)
	assert.Equal(t, stored.GetId(), u.Git.GetProjectId())
	equal(t, &hubloov1.GitState{
		SessionId: "ses_1", Cwd: api, ProjectId: stored.GetId(), IsRepo: true, Root: api, Branch: "feat",
		Head: "abc1234", Upstream: "origin/feat", Ahead: 2, Behind: 1, Added: 10, Removed: 3, DefaultBranch: "main",
		CommitCount: 1, Commits: []*hubloov1.GitCommit{{
			Sha: "abc1234def", ShortSha: "abc1234", Subject: "add the login", Time: u.Git.GetCommits()[0].GetTime(),
		}},
	}, u.Git)
	assert.True(t, firstCommit.Time.Equal(u.Git.GetCommits()[0].GetTime().AsTime()))
	assert.Equal(t, []string{"refs/remotes/origin/main"}, h.repo.basesAsked())
	assert.Equal(t, map[string]int{api: 1}, h.watcher.watches())
	got, ok := h.tracker.State(h.owner, "ses_1")
	require.True(t, ok)
	equal(t, u.Git, got)
}

func TestAPokeSendsOnlyAChange(t *testing.T) {
	h := newHarness(t, nil)
	h.repo.gate = make(chan read)
	h.track(t, "ses_1", api)
	h.repo.gate <- read{}
	h.next(t)

	h.tracker.Poke(h.owner, "ses_1")
	h.repo.gate <- read{}
	h.tracker.Poke(h.owner, "ses_1")
	// The third read has started, so the second, which saw no change, has ended.
	h.repo.gate <- read{}
	assert.Empty(t, h.updates, "an unchanged state was sent")
	h.repo.updateAPI(func(st *workspace.State) { st.Added = 42 })
	h.tracker.Poke(h.owner, "ses_1")
	h.repo.gate <- read{}
	u := h.next(t)

	assert.Equal(t, int32(42), u.Git.GetAdded())
	assert.Nil(t, u.Project)
}

func TestTrackingTheSameFolderAgainReadsTheStateAgain(t *testing.T) {
	h := newHarness(t, nil)
	h.track(t, "ses_1", api)
	h.next(t)

	h.repo.updateAPI(func(st *workspace.State) { st.Ahead = 0 })
	h.track(t, "ses_1", api+"/")
	u := h.next(t)

	assert.Equal(t, int32(0), u.Git.GetAhead())
	assert.Equal(t, map[string]int{api: 1}, h.watcher.watches())
}

func TestAChangeOfTheGitDirectoryWakesEverySessionOfTheFolder(t *testing.T) {
	h := newHarness(t, nil)
	h.track(t, "ses_1", api)
	first := h.next(t)
	h.track(t, "ses_2", api)
	second := h.next(t)
	require.NotNil(t, first.Project)
	assert.Nil(t, second.Project, "the project was already known")
	assert.Equal(t, first.Git.GetProjectId(), second.Git.GetProjectId())

	changed := apiState()
	changed.Head = "fff0000"
	h.watcher.changes <- workspace.Change{Dir: "/elsewhere"}
	h.watcher.changes <- workspace.Change{Dir: api, State: changed}
	got := map[string]string{}
	for range 2 {
		u := h.next(t)
		got[u.SessionID] = u.Git.GetHead()
	}

	assert.Equal(t, map[string]string{"ses_1": "fff0000", "ses_2": "fff0000"}, got)
}

func TestTheStateOfAChangeIsUsedWithoutRunningGitAgain(t *testing.T) {
	h := newHarness(t, nil)
	h.repo.gate = make(chan read)
	h.track(t, "ses_1", api)
	h.repo.gate <- read{}
	h.next(t)

	// No read is let through: the state can only come from the change.
	changed := apiState()
	changed.Removed = 99
	h.watcher.changes <- workspace.Change{Dir: api, State: changed}
	u := h.next(t)

	assert.Equal(t, int32(99), u.Git.GetRemoved())
}

func TestAChangeOfAFolderTheSessionLeftIsIgnored(t *testing.T) {
	h := newHarness(t, nil)
	h.repo.gate = make(chan read)
	h.track(t, "ses_1", api)
	h.repo.gate <- read{}
	h.next(t)
	h.track(t, "ses_1", apiFeat)
	h.repo.gate <- read{}
	h.next(t)

	// No read is let through: only the change of the worktree can be sent.
	h.watcher.changes <- workspace.Change{Dir: api, State: workspace.State{}}
	changed := worktreeState()
	changed.Added = 5
	h.watcher.changes <- workspace.Change{Dir: apiFeat, State: changed}
	u := h.next(t)

	assert.Equal(t, apiFeat, u.Git.GetCwd())
	assert.Equal(t, int32(5), u.Git.GetAdded())
}

func TestTheStateIsReadAgainOnEveryTick(t *testing.T) {
	h := newHarness(t, nil)
	h.track(t, "ses_1", api)
	h.next(t)

	h.repo.updateAPI(func(st *workspace.State) { st.Behind = 7 })
	h.clock.tick(t)
	u := h.next(t)

	assert.Equal(t, int32(7), u.Git.GetBehind())
}

func TestAnAgentMovingIntoAWorktreeKeepsItsProject(t *testing.T) {
	h := newHarness(t, nil)
	h.track(t, "ses_1", api)
	first := h.next(t)

	h.track(t, "ses_1", apiFeat)
	u := h.next(t)

	assert.Nil(t, u.Project)
	assert.Equal(t, first.Git.GetProjectId(), u.Git.GetProjectId())
	assert.Equal(t, apiFeat, u.Git.GetCwd())
	assert.Equal(t, "api-feat", u.Git.GetWorktree())
	assert.Equal(t, "fix", u.Git.GetBranch())
	assert.Equal(t, map[string]int{apiFeat: 1}, h.watcher.watches())
}

func TestAnotherCloneOfTheRemoteKeepsTheProject(t *testing.T) {
	h := newHarness(t, nil)
	clone := apiState()
	clone.Root, clone.GitDir, clone.CommonDir = "/elsewhere/api", "/elsewhere/api/.git", "/elsewhere/api/.git"
	h.repo.set("/elsewhere/api", clone)
	h.track(t, "ses_1", api)
	first := h.next(t)

	h.track(t, "ses_2", "/elsewhere/api")
	u := h.next(t)

	assert.Nil(t, u.Project)
	assert.Equal(t, first.Git.GetProjectId(), u.Git.GetProjectId())
	stored, err := h.projects.Get(t.Context(), h.owner, first.Git.GetProjectId())
	require.NoError(t, err)
	assert.Equal(t, api, stored.GetFolder())
}

func TestAProjectNamedInLowerCaseIsSentAgainWithTheCaseOfItsName(t *testing.T) {
	h := newHarness(t, nil)
	old := &hubloov1.Project{Name: "api", Remote: "github.com/hubloo/api", Folder: api}
	_, err := h.projects.Ensure(t.Context(), h.owner, old)
	require.NoError(t, err)
	h.repo.updateAPI(func(st *workspace.State) { st.RemoteName = "API" })

	h.track(t, "ses_1", api)
	u := h.next(t)

	require.NotNil(t, u.Project)
	assert.Equal(t, old.GetId(), u.Project.GetId())
	assert.Equal(t, "API", u.Project.GetName())
}

func TestAProjectChangedByARemoteIsSent(t *testing.T) {
	h := newHarness(t, nil)
	h.repo.updateAPI(func(st *workspace.State) { st.Remote = "" })
	h.track(t, "ses_1", api)
	local := h.next(t)
	require.NotNil(t, local.Project)
	assert.Empty(t, local.Project.GetRemote())

	h.repo.updateAPI(func(st *workspace.State) { st.Remote = "github.com/hubloo/api" })
	h.tracker.Poke(h.owner, "ses_1")
	u := h.next(t)

	require.NotNil(t, u.Project)
	assert.Equal(t, "github.com/hubloo/api", u.Project.GetRemote())
	assert.NotEqual(t, local.Project.GetId(), u.Project.GetId())
	assert.Equal(t, u.Project.GetId(), u.Git.GetProjectId())
}

func TestAFolderOutsideARepositoryHasOnlyItsFolder(t *testing.T) {
	h := newHarness(t, nil)

	h.track(t, "ses_1", "/tmp/scratch")
	u := h.next(t)

	assert.Nil(t, u.Project)
	equal(t, &hubloov1.GitState{SessionId: "ses_1", Cwd: "/tmp/scratch"}, u.Git)
	assert.Empty(t, h.repo.basesAsked())
	listed, err := h.projects.List(t.Context(), h.owner)
	require.NoError(t, err)
	assert.Empty(t, listed)

	h.repo.set("/tmp/scratch", apiState())
	h.tracker.Poke(h.owner, "ses_1")
	assert.NotNil(t, h.next(t).Project)
	h.repo.set("/tmp/scratch", workspace.State{})
	h.tracker.Poke(h.owner, "ses_1")
	assert.Empty(t, h.next(t).Git.GetProjectId())
}

func TestADeletedFolderIsOutsideAnyRepository(t *testing.T) {
	h := newHarness(t, nil)
	h.track(t, "ses_1", api)
	h.next(t)

	h.repo.failState(fmt.Errorf("stat: %w", workspace.ErrDirectoryNotFound))
	h.tracker.Poke(h.owner, "ses_1")
	u := h.next(t)

	equal(t, &hubloov1.GitState{SessionId: "ses_1", Cwd: api}, u.Git)
}

func TestObserveReadsTheStateAgainAfterACommandThatChangesGit(t *testing.T) {
	h := newHarness(t, nil)
	h.track(t, "ses_1", api)
	h.next(t)

	assert.Equal(t, project.Reaction{}, h.tracker.Observe(h.owner, "ses_1", "ls"))
	assert.Equal(t, project.Reaction{PullRequest: true}, h.tracker.Observe(h.owner, "ses_1", "gh pr create --fill"))
	h.repo.updateAPI(func(st *workspace.State) { st.Ahead = 0 })
	assert.Equal(t, project.Reaction{Git: true, PullRequest: true}, h.tracker.Observe(h.owner, "ses_1", "git push"))
	u := h.next(t)

	assert.Equal(t, int32(0), u.Git.GetAhead())
}

func TestTheCountOfTheCommitsIsMarkedTruncatedPastItsBound(t *testing.T) {
	h := newHarness(t, nil)
	commits := make([]workspace.Commit, 600)
	for i := range commits {
		commits[i] = workspace.Commit{SHA: fmt.Sprintf("sha%d", i)}
	}
	h.repo.setCommits(commits)

	h.track(t, "ses_1", api)
	u := h.next(t)

	assert.Equal(t, int32(500), u.Git.GetCommitCount())
	assert.True(t, u.Git.GetCommitCountTruncated())
}

func TestACountOfExactlyTheBoundIsNotTruncated(t *testing.T) {
	h := newHarness(t, nil)
	h.repo.setCommits(make([]workspace.Commit, 500))

	h.track(t, "ses_1", api)
	u := h.next(t)

	assert.Equal(t, int32(500), u.Git.GetCommitCount())
	assert.False(t, u.Git.GetCommitCountTruncated())
}

func TestTheCommitsOfTheBranchAreTheNewestAndCounted(t *testing.T) {
	h := newHarness(t, nil)
	commits := make([]workspace.Commit, 25)
	for i := range commits {
		commits[i] = workspace.Commit{SHA: fmt.Sprintf("sha%d", i), Subject: fmt.Sprintf("commit %d", i), Time: time.Unix(int64(i), 0)}
	}
	h.repo.setCommits(commits)

	h.track(t, "ses_1", api)
	u := h.next(t)

	assert.Equal(t, int32(25), u.Git.GetCommitCount())
	assert.False(t, u.Git.GetCommitCountTruncated())
	require.Len(t, u.Git.GetCommits(), 20)
	assert.Equal(t, "sha0", u.Git.GetCommits()[0].GetSha())
	assert.Equal(t, "sha19", u.Git.GetCommits()[19].GetSha())
}

func TestTheCommitsAreCountedFromTheUpstreamWithoutADefaultBranch(t *testing.T) {
	h := newHarness(t, nil)
	h.repo.updateAPI(func(st *workspace.State) { st.DefaultBranch = "" })
	h.track(t, "ses_1", api)
	h.next(t)

	h.repo.updateAPI(func(st *workspace.State) { st.Upstream = "" })
	h.tracker.Poke(h.owner, "ses_1")
	h.next(t)

	assert.Equal(t, []string{"origin/feat", ""}, h.repo.basesAsked())
}

func TestTheHistoryOfHeadReplacesABaseThatIsGone(t *testing.T) {
	h := newHarness(t, nil)
	h.repo.failCommits("refs/remotes/origin/main", fmt.Errorf("main: %w", workspace.ErrUnknownRevision))

	h.track(t, "ses_1", api)
	u := h.next(t)

	assert.Equal(t, int32(1), u.Git.GetCommitCount())
	assert.Equal(t, []string{"refs/remotes/origin/main", ""}, h.repo.basesAsked())
}

func TestAFailureToReadSendsNothingUntilAReadSucceeds(t *testing.T) {
	h := newHarness(t, nil)
	h.repo.gate = make(chan read)
	h.track(t, "ses_1", api)
	h.repo.gate <- read{stateErr: errBoom}

	h.tracker.Poke(h.owner, "ses_1")
	// The second read has started, so the first, whose state failed, has ended.
	h.repo.gate <- read{commitsErr: errBoom}
	assert.Empty(t, h.updates, "a read whose state failed was sent")
	h.tracker.Poke(h.owner, "ses_1")
	// The third read sends at once, so the first update must be its own: one the second read sent
	// despite its failed commits would come first, without them.
	h.repo.gate <- read{}
	u := h.next(t)

	assert.Equal(t, int32(1), u.Git.GetCommitCount(), "a read whose commits failed was sent")
	assert.NotNil(t, u.Project, "the project is announced by the first update sent")
	h.tracker.Poke(h.owner, "ses_1")
	h.repo.gate <- read{}
	h.tracker.Poke(h.owner, "ses_1")
	// The fifth read has started, so the fourth, which saw no change, has ended.
	h.repo.gate <- read{}
	assert.Empty(t, h.updates, "an unchanged state was sent")
	_, ok := h.tracker.State(h.owner, "ses_2")
	assert.False(t, ok)
}

func TestAProjectThatCannotBeStoredIsFoundAgainLater(t *testing.T) {
	projects := mocks.NewProjectRepository(t)
	failed := make(chan struct{})
	projects.EXPECT().Ensure(mock.Anything, "usr_1", mock.Anything).Return(false, errBoom).
		Run(func(context.Context, string, *hubloov1.Project) { close(failed) }).Once()
	projects.EXPECT().Ensure(mock.Anything, "usr_1", mock.Anything).
		RunAndReturn(func(_ context.Context, _ string, p *hubloov1.Project) (bool, error) {
			p.Id = "prj_1"
			return true, nil
		}).Once()
	h := newHarness(t, projects)
	h.track(t, "ses_1", api)
	<-failed
	_, ok := h.tracker.State(h.owner, "ses_1")
	assert.False(t, ok)

	h.tracker.Poke(h.owner, "ses_1")
	u := h.next(t)

	assert.Equal(t, "prj_1", u.Git.GetProjectId())
	assert.Equal(t, "prj_1", u.Project.GetId())
}

func TestAFolderThatCannotBeReadYetIsFollowed(t *testing.T) {
	h := newHarness(t, nil)
	h.watcher.watchErr = workspace.ErrDirectoryNotFound
	h.repo.set("/soon", apiState())

	require.NoError(t, h.tracker.Track(t.Context(), h.owner, "ses_1", "/soon"))
	u := h.next(t)

	assert.True(t, u.Git.GetIsRepo())
	assert.Equal(t, map[string]int{"/soon": 1}, h.watcher.watches())
	h.tracker.Untrack(h.owner, "ses_1")
	assert.Empty(t, h.watcher.watches())
}

func TestTrackFailsOnceTheWatcherIsClosed(t *testing.T) {
	h := newHarness(t, nil)
	h.watcher.watchErr = workspace.ErrWatcherClosed

	err := h.tracker.Track(t.Context(), h.owner, "ses_1", api)

	require.ErrorIs(t, err, workspace.ErrWatcherClosed)
	assert.Empty(t, h.watcher.watches())
	_, ok := h.tracker.State(h.owner, "ses_1")
	assert.False(t, ok)
}

func TestTheSessionsAreScopedToTheirUser(t *testing.T) {
	h := newHarness(t, nil)
	h.track(t, "ses_1", api)
	h.next(t)

	h.tracker.Untrack("usr_other", "ses_1")
	h.tracker.Poke("usr_other", "ses_1")
	_, theirs := h.tracker.State("usr_other", "ses_1")
	_, mine := h.tracker.State(h.owner, "ses_1")

	assert.False(t, theirs)
	assert.True(t, mine)
	assert.Equal(t, map[string]int{api: 1}, h.watcher.watches())
}

func TestAnUntrackedSessionSendsNothingMore(t *testing.T) {
	projects := mocks.NewProjectRepository(t)
	entered, release := make(chan struct{}), make(chan struct{})
	projects.EXPECT().Ensure(mock.Anything, "usr_1", mock.Anything).
		RunAndReturn(func(_ context.Context, _ string, p *hubloov1.Project) (bool, error) {
			close(entered)
			<-release
			p.Id = "prj_old"
			return true, nil
		}).Once()
	projects.EXPECT().Ensure(mock.Anything, "usr_1", mock.Anything).
		RunAndReturn(func(_ context.Context, _ string, p *hubloov1.Project) (bool, error) {
			p.Id = "prj_new"
			return true, nil
		}).Once()
	h := newHarness(t, projects)
	h.track(t, "ses_1", api)
	<-entered

	h.tracker.Untrack(h.owner, "ses_1")
	h.track(t, "ses_1", api)
	u := h.next(t)
	close(release)
	require.NoError(t, h.tracker.Close())

	assert.Equal(t, "prj_new", u.Git.GetProjectId())
	assert.Empty(t, h.updates, "the old goroutine sent an update")
}

func TestUntrackStopsFollowingTheSession(t *testing.T) {
	h := newHarness(t, nil)
	h.track(t, "ses_1", api)
	h.next(t)

	h.tracker.Untrack(h.owner, "ses_1")
	h.tracker.Untrack(h.owner, "ses_1")
	h.tracker.Poke(h.owner, "ses_1")

	assert.Empty(t, h.watcher.watches())
	_, ok := h.tracker.State(h.owner, "ses_1")
	assert.False(t, ok)
	assert.Equal(t, project.Reaction{Git: true}, h.tracker.Observe(h.owner, "ses_1", "git commit -m x"))
}

func TestAnUnsubscribedFunctionGetsNothing(t *testing.T) {
	h := newHarness(t, nil)
	others := make(chan project.Update, 4)
	unsubscribe := h.tracker.Subscribe(func(u project.Update) { others <- u })
	unsubscribe()

	h.track(t, "ses_1", api)
	h.next(t)

	assert.Empty(t, others)
}

func TestCloseStopsEverySession(t *testing.T) {
	h := newHarness(t, nil)
	h.track(t, "ses_1", api)
	h.track(t, "ses_2", apiFeat)

	require.NoError(t, h.tracker.Close())
	require.NoError(t, h.tracker.Close())

	assert.Empty(t, h.watcher.watches())
	h.clock.allStopped(t)
	require.ErrorIs(t, h.tracker.Track(t.Context(), h.owner, "ses_3", api), project.ErrTrackerClosed)
}

func TestTheTrackerStopsWithTheChangesOfTheWatcher(t *testing.T) {
	h := newHarness(t, nil)
	require.NoError(t, h.watcher.Close())

	h.track(t, "ses_1", api)

	assert.NotNil(t, h.next(t).Git)
}

func TestModuleProvidesTheTracker(t *testing.T) {
	var tracker project.Tracker
	app := fxtest.New(t,
		fx.Supply(zerolog.Nop(), fx.Annotate(newFakeRepo(), fx.As(new(workspace.GitRepository))),
			fx.Annotate(newFakeWatcher(), fx.As(new(workspace.Watcher))),
			fx.Annotate(mocks.NewProjectRepository(t), fx.As(new(project.ProjectRepository)))),
		project.Module, fx.Populate(&tracker))
	app.RequireStart().RequireStop()

	require.ErrorIs(t, tracker.Track(t.Context(), "usr_1", "ses_1", api), project.ErrTrackerClosed)
}

func TestUntrackWaitsOnlyForTheUpdatesOfItsSession(t *testing.T) {
	h := newHarness(t, nil)
	h.track(t, "ses_2", apiFeat)
	h.next(t)
	delivering, release := make(chan struct{}), make(chan struct{})
	h.tracker.Subscribe(func(u project.Update) {
		if u.SessionID == "ses_1" {
			close(delivering)
			<-release
		}
	})
	h.track(t, "ses_1", api)
	<-delivering

	untracked := make(chan struct{})
	go func() {
		h.tracker.Untrack(h.owner, "ses_2")
		close(untracked)
	}()
	select {
	case <-untracked:
	case <-time.After(10 * time.Second):
		t.Fatal("Untrack waited for the update of another session")
	}
	close(release)
}
