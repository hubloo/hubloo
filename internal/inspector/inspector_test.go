package inspector_test

import (
	"context"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/connector"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/inspector"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/project"
)

const (
	ses   = "ses_1"
	token = "gho_secret"
)

var (
	withToken = &hubloov1.SessionSettings{Credentials: map[string]string{"github": token}}
	feature   = connector.Target{
		Repo:   connector.RepoRef{Host: "github.com", Owner: "hubloo", Name: "api"},
		Branch: "feat/login", Credential: connector.NewCredential(token),
	}
	api = &hubloov1.Project{Id: "prj_1", Remote: "github.com/hubloo/api", Name: "api", Folder: "/work"}
)

// gitOn is a git state of the session on branch, in the repository of api.
func gitOn(sessionID, branch string) project.Update {
	return project.Update{
		SessionID: sessionID,
		Git: &hubloov1.GitState{
			SessionId: sessionID, Cwd: "/work", ProjectId: api.GetId(), IsRepo: true, Root: "/work",
			Branch: branch, DefaultBranch: "main", Ahead: 2, Added: 3, Removed: 1,
			Commits: []*hubloov1.GitCommit{{
				Sha: "abcdef1234", ShortSha: "abcdef1", Subject: "fix the login", Time: timestamppb.New(epoch.Add(-time.Hour)),
			}},
		},
		Project: api,
	}
}

func toolCall(id, name, input string, status hubloov1.ToolCallStatus) executor.ItemUpserted {
	return executor.ItemUpserted{Item: &hubloov1.Item{
		Id: "itm_" + id, SessionId: ses, CreateTime: timestamppb.New(epoch),
		Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
			ToolUseId: id, Name: name, InputJson: input, Status: status,
		}},
	}}
}

func background(id, command string, shell bool, status executor.BackgroundStatus) executor.BackgroundTask {
	return executor.BackgroundTask{ID: id, Command: command, Shell: shell, Status: status}
}

const (
	running   = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING
	succeeded = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED
	failed    = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_FAILED
)

func TestWhatTheAgentReportsFeedsItsModules(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)

	e.inspector.Apply(t.Context(), e.owner, ses, executor.Usage{ContextTokens: 50000, ContextWindow: 200000})
	e.inspector.Apply(t.Context(), e.owner, ses, executor.ItemUpserted{Item: &hubloov1.Item{
		Content: &hubloov1.Item_TurnEnded{TurnEnded: &hubloov1.TurnEnded{DurationMs: 125000}},
	}})
	e.inspector.Apply(t.Context(), e.owner, ses, executor.Limits{Limits: []executor.Limit{
		{Kind: "five_hour", Fraction: 0.5, Reset: epoch.Add(2 * time.Hour), Status: executor.LimitWarning},
		{Kind: "seven_day", Fraction: 0.25, Reset: epoch.Add(-time.Hour), Status: executor.LimitReached},
		{Kind: "a_new_one", Fraction: 0.1},
	}})
	e.inspector.Apply(t.Context(), e.owner, ses, executor.Tasks{Tasks: []executor.Task{
		{ID: "1", Subject: "Read the code", Status: "completed"},
		{ID: "2", Subject: "Fix the login", ActiveForm: "Fixing the login", Status: "in_progress"},
		{ID: "3", Subject: "Test it", Status: "pending"},
	}})

	assert.Contains(t, e.shown(t, ses, "context"), "fraction:0.25")
	assert.NotContains(t, e.shown(t, ses, "context"), "Durée", "the time worked is not shown")
	limits := e.shown(t, ses, "limits")
	assert.Contains(t, limits, `label:"Session"`)
	assert.Contains(t, limits, "tone:TONE_WARNING", "a limit near its end is colored")
	assert.NotContains(t, limits, "TONE_DANGER", "a status does not outlive its window")
	assert.Contains(t, limits, `label:"Semaine"`)
	assert.Contains(t, limits, `label:"a_new_one"`)
	assert.Contains(t, limits, "trailing_text:", "the reset still to come titles the limits")
	tasks := e.shown(t, ses, "tasks")
	assert.Contains(t, tasks, "Read the code")
	assert.Contains(t, tasks, "Fixing the login")
	assert.Contains(t, tasks, "Test it")
	assert.NotEmpty(t, e.published(), "the states are published once journaled")
}

func TestTheModulesOfASessionNotFollowedStayStill(t *testing.T) {
	t.Parallel()
	e := newEnv(t)

	e.inspector.Apply(t.Context(), e.owner, ses, executor.Tasks{Tasks: []executor.Task{{Subject: "a", Status: "pending"}}})
	e.tracker.send(gitOn(ses, "feat/login"))
	e.inspector.View(ses, true)

	assert.Empty(t, e.journal(t))
}

func TestTheUpdatesTheModulesDoNotReadChangeNothing(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)

	e.inspector.Apply(t.Context(), e.owner, ses, executor.StateChanged{})
	e.inspector.Apply(t.Context(), e.owner, ses, executor.ItemUpserted{Item: &hubloov1.Item{
		Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "hi"}},
	}})
	e.inspector.Apply(t.Context(), e.owner, ses, executor.ItemUpserted{Item: &hubloov1.Item{
		AgentId: "toolu_9",
		Content: &hubloov1.Item_TurnEnded{TurnEnded: &hubloov1.TurnEnded{DurationMs: 1}},
	}})

	assert.Empty(t, e.journal(t))
}

func TestSubAgentsShowWhileOneRuns(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)

	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t1", "Agent", `{"description":"Explore the code"}`, running))
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t2", "Task", `{"subagent_type":"reviewer"}`, running))
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t2", "Task", `{"subagent_type":"reviewer"}`, running))
	e.advance(90 * time.Second)
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t1", "Agent", `{"description":"Explore the code"}`, succeeded))

	shown := e.shown(t, ses, "agents")
	assert.Contains(t, shown, "Explore the code")
	assert.Contains(t, shown, "reviewer")
	assert.Contains(t, shown, `trailing_value:"1 min"`)
	assert.Contains(t, shown, "trailing_since:", "the app keeps the time of the running one going")

	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t2", "Task", `{}`, failed))
	assert.Empty(t, e.shown(t, ses, "agents"), "the block goes once none runs")

	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t3", "Agent", `{}`, running))
	shown = e.shown(t, ses, "agents")
	assert.Contains(t, shown, `text:"Agent"`)
	assert.NotContains(t, shown, "Explore the code", "a new batch starts empty")
}

func TestASubAgentResumedCountsItsTimeFromThen(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)
	since := func(d time.Duration) string {
		return fmt.Sprintf("seconds:%d", epoch.Add(d).Unix())
	}

	// Resumed while another still runs, the sub-agent stays in its batch.
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t1", "Agent", `{"description":"Review the routes"}`, running))
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t2", "Agent", `{"description":"Read the docs"}`, running))
	e.advance(time.Minute)
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t1", "Agent", `{"description":"Review the routes"}`, succeeded))
	e.advance(10 * time.Minute)
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t1", "Agent", `{"description":"Review the routes"}`, running))
	assert.Equal(t, 2, strings.Count(e.shown(t, ses, "agents"), "STATUS_KIND_RUNNING"))
	assert.Contains(t, e.shown(t, ses, "agents"), since(11*time.Minute))

	// Resumed in a later batch, it joins it.
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t1", "Agent", `{"description":"Review the routes"}`, succeeded))
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t2", "Agent", `{"description":"Read the docs"}`, succeeded))
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t3", "Agent", `{"description":"Fix the tests"}`, running))
	e.advance(time.Hour)
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t1", "Agent", `{"description":"Review the routes"}`, running))
	shown := e.shown(t, ses, "agents")
	assert.NotContains(t, shown, "Read the docs")
	assert.Contains(t, shown, "Fix the tests")
	assert.Contains(t, shown, since(71*time.Minute))
}

func TestBackgroundTasksShowWhileOneRuns(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)
	serve := "npm run dev\n# until stopped"

	e.inspector.Apply(t.Context(), e.owner, ses, background("b1", "Start the dev server", false, executor.BackgroundRunning))
	e.inspector.Apply(t.Context(), e.owner, ses, background("b1", serve, true, executor.BackgroundRunning))
	e.inspector.Apply(t.Context(), e.owner, ses, background("b2", "go test ./...", true, executor.BackgroundRunning))
	e.advance(90 * time.Second)
	e.inspector.Apply(t.Context(), e.owner, ses, background("b2", "go test ./...", true, executor.BackgroundFailed))

	shown := e.shown(t, ses, "background")
	assert.NotContains(t, shown, "Start the dev server", "the command replaces what the agent said of it")
	assert.Contains(t, shown, `text:"npm run dev"`)
	assert.Contains(t, shown, `tooltip:"npm run dev\n# until stopped"`)
	assert.Contains(t, shown, "STATUS_KIND_FAILED")
	assert.Contains(t, shown, `trailing_value:"1 min"`)
	assert.Contains(t, shown, "trailing_since:", "the app keeps the time of the running one going")

	e.inspector.Apply(t.Context(), e.owner, ses, background("b1", serve, true, executor.BackgroundStopped))
	assert.Empty(t, e.shown(t, ses, "background"), "the block goes once none runs")

	e.inspector.Apply(t.Context(), e.owner, ses, background("b2", "go test ./...", true, executor.BackgroundSucceeded))
	e.inspector.Apply(t.Context(), e.owner, ses, background("b9", "make lint", true, executor.BackgroundFailed))
	assert.Empty(t, e.shown(t, ses, "background"), "the end of a task not running changes nothing")

	e.inspector.Apply(t.Context(), e.owner, ses, background("b3", "make watch", true, executor.BackgroundRunning))
	shown = e.shown(t, ses, "background")
	assert.Contains(t, shown, `text:"make watch"`)
	assert.NotContains(t, shown, "npm run dev", "a new batch starts empty")
}

func TestTheWorkAnAgentLeavesInTheBackgroundIsTold(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	assert.False(t, e.inspector.WorksBehind(ses), "a session not followed has none")
	e.follow(t, ses, nil)
	assert.False(t, e.inspector.WorksBehind(ses))

	e.inspector.Apply(t.Context(), e.owner, ses, background("b1", "go test ./...", true, executor.BackgroundRunning))
	e.inspector.Apply(t.Context(), e.owner, ses, executor.TurnEnded{})
	assert.True(t, e.inspector.WorksBehind(ses), "a command outlives the turn")
	e.inspector.Apply(t.Context(), e.owner, ses, background("b1", "go test ./...", true, executor.BackgroundSucceeded))
	assert.False(t, e.inspector.WorksBehind(ses))

	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t1", "Agent", `{"description":"Explore the code"}`, running))
	assert.True(t, e.inspector.WorksBehind(ses), "so does a sub-agent")
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("t1", "Agent", `{"description":"Explore the code"}`, succeeded))
	assert.False(t, e.inspector.WorksBehind(ses))
}

func TestABackgroundTaskEndedWithoutAWordLeavesTheBlock(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)

	e.inspector.Apply(t.Context(), e.owner, ses, background("b1", "make watch", true, executor.BackgroundRunning))
	e.inspector.Apply(t.Context(), e.owner, ses, background("b2", "Watch the deploy", false, executor.BackgroundRunning))
	e.inspector.Apply(t.Context(), e.owner, ses, background("b1", "make watch", true, executor.BackgroundUnknown))

	shown := e.shown(t, ses, "background")
	assert.NotContains(t, shown, "make watch")
	assert.Contains(t, shown, `text:"Watch the deploy"`)

	e.advance(5 * time.Minute)
	e.inspector.Apply(t.Context(), e.owner, ses, background("b1", "make watch", true, executor.BackgroundRunning))
	shown = e.shown(t, ses, "background")
	assert.Contains(t, shown, `text:"make watch"`, "a task that runs again shows again")
}

func TestWhatTheAgentRanReadsTheGitStateAndThePullRequestAgain(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.tracker.send(gitOn(ses, "feat/login"))
	e.tracker.reaction = project.Reaction{Git: true, PullRequest: true}

	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("b1", "Bash", `{"command":"git push"}`, running))
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("b1", "Bash", `{"command":"git push"}`, succeeded))
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("b1", "Bash", `{"command":"git push"}`, succeeded))

	pokes, observed := e.tracker.snapshot()
	assert.Equal(t, []string{"git push"}, observed, "a command is observed once, once it ran")
	assert.Empty(t, pokes, "the tracker reads git again itself after a git command")
	_, _, _, pullPokes := e.poller.state()
	assert.Equal(t, 1, pullPokes)

	e.tracker.reaction = project.Reaction{}
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("b2", "Bash", `{"command":"rm -rf build"}`, failed))
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("b3", "Bash", `not json`, succeeded))
	e.inspector.Apply(t.Context(), e.owner, ses, executor.ItemUpserted{Item: &hubloov1.Item{
		Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
			ToolUseId: "e1", Name: "Edit", FilePath: "/work/main.go", Status: succeeded,
		}},
	}})
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("r1", "Read", `{}`, succeeded))
	e.inspector.Apply(t.Context(), e.owner, ses, executor.TurnEnded{})

	pokes, observed = e.tracker.snapshot()
	assert.Equal(t, []string{"git push", "rm -rf build"}, observed)
	assert.Equal(t, []string{ses, ses, ses, ses}, pokes)
	_, _, _, pullPokes = e.poller.state()
	assert.Equal(t, 1, pullPokes, "a command that changes no pull request reads none")
}

func TestAToolCallSeenAgainAfterItsTurnIsObservedAgain(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)

	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("b1", "Bash", `{"command":"make"}`, succeeded))
	e.inspector.Apply(t.Context(), e.owner, ses, executor.TurnEnded{})
	e.inspector.Apply(t.Context(), e.owner, ses, toolCall("b1", "Bash", `{"command":"make"}`, succeeded))

	_, observed := e.tracker.snapshot()
	assert.Equal(t, []string{"make", "make"}, observed)
}

func TestTheGitStateIsJournaledWithTheModulesItChanges(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)

	e.tracker.send(gitOn(ses, "feat/login"))

	journal := e.journal(t)
	require.GreaterOrEqual(t, len(journal), 2)
	assert.Equal(t, "prj_1", journal[0].GetProject().GetId(), "the project comes before the state that names it")
	assert.Equal(t, "feat/login", journal[1].GetGit().GetBranch())
	git := e.shown(t, ses, "git")
	assert.Contains(t, git, "feat/login")
	assert.Contains(t, git, `trailing_value:"↑2"`)
	assert.Contains(t, git, `text:"api"`)
	assert.Contains(t, e.shown(t, ses, "commits"), "fix the login")
	assert.Empty(t, e.shown(t, ses, "ci"), "no pull request is read without a credential")
}

func TestTheCommitsFoldCountsTheWholeBranch(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)
	u := gitOn(ses, "feat/login")
	for i := range 4 {
		u.Git.Commits = append(u.Git.Commits, &hubloov1.GitCommit{Sha: fmt.Sprintf("%07d", i), Subject: "older"})
	}
	u.Git.CommitCount = 40

	e.tracker.send(u)

	assert.Contains(t, e.shown(t, ses, "commits"), `more_label:"37 de plus"`)
}

func TestTheCommitsFoldGivesALowerBoundOnATruncatedCount(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)
	u := gitOn(ses, "feat/login")
	for i := range 4 {
		u.Git.Commits = append(u.Git.Commits, &hubloov1.GitCommit{Sha: fmt.Sprintf("%07d", i), Subject: "older"})
	}
	u.Git.CommitCount = 500
	u.Git.CommitCountTruncated = true

	e.tracker.send(u)

	assert.Contains(t, e.shown(t, ses, "commits"), `more_label:"plus de 497"`)
}

func TestTheProjectOfAGitStateIsReadWhenTheUpdateDoesNotBringIt(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.projects.projects["prj_1"] = api
	e.follow(t, ses, nil)
	u := gitOn(ses, "feat/login")
	u.Project = nil

	e.tracker.send(u)
	e.tracker.send(gitOn(ses, "feat/other"))
	u.Git.Branch = "feat/third"
	e.tracker.send(u)

	assert.Equal(t, 1, e.projects.gets, "a known project is not read again")
	assert.Contains(t, e.shown(t, ses, "git"), `text:"api"`)
}

func TestAProjectThatCannotBeReadLeavesTheFolderOfTheRepository(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	u := gitOn(ses, "feat/login")
	u.Project = nil
	u.Git.Root = "/src/web"

	e.tracker.send(u)

	assert.Contains(t, e.shown(t, ses, "git"), `text:"web"`)
	watched, _, _, _ := e.poller.state()
	assert.Empty(t, watched, "without its remote, no pull request is watched")
}

func TestOutsideARepositoryNothingOfGitShows(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)

	e.tracker.send(project.Update{SessionID: ses, Git: &hubloov1.GitState{SessionId: ses, Cwd: "/work"}})

	assert.Empty(t, e.shown(t, ses, "git"))
	assert.Equal(t, "/work", e.journal(t)[0].GetGit().GetCwd())
}

func TestThePullRequestOfTheBranchIsWatchedWithTheCredentialOfTheSession(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)

	e.tracker.send(gitOn(ses, "feat/login"))
	e.tracker.send(gitOn(ses, "feat/login"))

	watched, watches, _, _ := e.poller.state()
	assert.Equal(t, []connector.Target{feature}, watched)
	assert.Equal(t, 1, watches, "a branch is watched once")
}

func TestTheWatchFollowsTheBranch(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.tracker.send(gitOn(ses, "feat/login"))

	e.tracker.send(gitOn(ses, "feat/signup"))
	moved, _, unwatched, _ := e.poller.state()
	e.tracker.send(gitOn(ses, "main"))
	onMain, _, unwatchedOnMain, _ := e.poller.state()

	next := feature
	next.Branch = "feat/signup"
	assert.Equal(t, []connector.Target{next}, moved)
	assert.Equal(t, 1, unwatched)
	assert.Empty(t, onMain, "the default branch has no pull request of its own")
	assert.Equal(t, 2, unwatchedOnMain)
}

func TestNoPullRequestIsWatchedWithoutAConnectorOrACredential(t *testing.T) {
	t.Parallel()
	cases := map[string]struct {
		settings *hubloov1.SessionSettings
		remote   string
		branch   string
	}{
		"no credential":   {nil, "github.com/hubloo/api", "feat/login"},
		"no remote":       {withToken, "", "feat/login"},
		"a bad remote":    {withToken, "github.com", "feat/login"},
		"no connector":    {withToken, "example.com/hubloo/api", "feat/login"},
		"no pull request": {&hubloov1.SessionSettings{Credentials: map[string]string{"gitlab": token}}, "gitlab.com/hubloo/api", "feat/login"},
		"detached":        {withToken, "github.com/hubloo/api", ""},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			e := newEnv(t)
			e.follow(t, ses, c.settings)
			u := gitOn(ses, c.branch)
			u.Project = &hubloov1.Project{Id: "prj_1", Remote: c.remote, Name: "api"}

			e.tracker.send(u)

			watched, _, _, _ := e.poller.state()
			assert.Empty(t, watched)
		})
	}
}

func TestAWatchThePollerRefusesIsTriedAgain(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.poller.watchErr = connector.ErrClosed
	e.tracker.send(gitOn(ses, "feat/login"))

	e.poller.watchErr = nil
	e.tracker.send(gitOn(ses, "feat/login"))

	watched, _, _, _ := e.poller.state()
	assert.Equal(t, []connector.Target{feature}, watched)
}

func TestTheSessionsOfABranchShareItsWatch(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, "ses_1", withToken)
	e.follow(t, "ses_2", withToken)
	e.tracker.send(gitOn("ses_1", "feat/login"))
	e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{
		Number: 7, Title: "Fix the login", State: connector.PullRequestOpen,
	}})

	e.tracker.send(gitOn("ses_2", "feat/login"))
	_, watches, _, _ := e.poller.state()
	e.inspector.Unfollow("ses_1")
	stillWatched, _, _, _ := e.poller.state()
	e.inspector.Unfollow("ses_2")
	watched, _, _, _ := e.poller.state()

	assert.Equal(t, 1, watches)
	assert.Contains(t, e.shown(t, "ses_2", "git"), "#7", "a session joining a watch gets what was read")
	assert.Equal(t, []connector.Target{feature}, stillWatched)
	assert.Empty(t, watched)
}

func TestTheWatchIsQuickWhileTheAppShowsOneOfItsSessions(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, "ses_1", withToken)
	e.follow(t, "ses_2", withToken)
	e.tracker.send(gitOn("ses_1", "feat/login"))
	e.tracker.send(gitOn("ses_2", "feat/login"))

	e.inspector.View("ses_1", true)
	viewed := e.poller.focused(feature)
	e.inspector.View("ses_2", true)
	e.inspector.View("ses_1", false)
	stillViewed := e.poller.focused(feature)
	e.inspector.Unfollow("ses_2")
	afterUnfollow := e.poller.focused(feature)
	e.inspector.View("ses_1", false)

	assert.True(t, viewed)
	assert.True(t, stillViewed)
	assert.False(t, afterUnfollow)
	assert.False(t, e.poller.focused(feature))
}

func TestAViewedSessionIsQuickOnceItsBranchIsWatched(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.inspector.View(ses, true)

	e.tracker.send(gitOn(ses, "feat/login"))

	assert.True(t, e.poller.focused(feature))
}

func TestThePullRequestAndItsChecksFeedGitAndTheCI(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.tracker.send(gitOn(ses, "feat/login"))

	e.poller.send(connector.Update{
		Target: feature,
		PullRequest: &connector.PullRequest{
			Number: 142, Title: "Fix the login", URL: "https://github.com/hubloo/api/pull/142",
			State: connector.PullRequestOpen, HeadSHA: "abc",
		},
		Checks: connector.CheckSummary{Provider: "GitHub Actions", Total: 3, Checks: []connector.Check{
			{Name: "lint", Status: connector.CheckFailure, URL: "https://ci/lint"},
			{Name: "test", Status: connector.CheckRunning},
			{Name: "build", Status: connector.CheckSuccess, Duration: time.Minute},
		}},
	})
	e.poller.send(connector.Update{Target: connector.Target{Branch: "elsewhere"}})

	git := e.shown(t, ses, "git")
	assert.Contains(t, git, "Fix the login")
	assert.Contains(t, git, "#142")
	ci := e.shown(t, ses, "ci")
	assert.Contains(t, ci, "GitHub Actions")
	assert.Contains(t, ci, "lint")
	assert.Contains(t, ci, "test")
	assert.Contains(t, ci, "1 vérification réussie")
}

func TestEveryStateOfAPullRequestShows(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.tracker.send(gitOn(ses, "feat/login"))

	for _, state := range []connector.PullRequestState{connector.PullRequestMerged, connector.PullRequestClosed} {
		e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{Number: 1, State: state}})
		assert.Contains(t, e.shown(t, ses, "git"), "#1")
	}
	e.poller.send(connector.Update{Target: feature, Checks: connector.CheckSummary{Checks: []connector.Check{
		{Name: "queued", Status: connector.CheckQueued},
		{Name: "gone", Status: connector.CheckCancelled},
		{Name: "skipped", Status: connector.CheckSkipped},
	}}})
	ci := e.shown(t, ses, "ci")
	assert.Contains(t, ci, "queued")
	assert.Contains(t, ci, "gone")
	assert.NotContains(t, e.shown(t, ses, "git"), "#1")
}

// gitStates returns the git states of ses journaled so far, oldest first.
func (e *env) gitStates(t *testing.T) []*hubloov1.GitState {
	t.Helper()
	var out []*hubloov1.GitState
	for _, event := range e.journal(t) {
		if git := event.GetGit(); git.GetSessionId() == ses {
			out = append(out, git)
		}
	}
	return out
}

func TestTheGitStateCarriesThePullRequestOfTheBranch(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.tracker.send(gitOn(ses, "feat/login"))
	require.Len(t, e.gitStates(t), 1)
	assert.Nil(t, e.gitStates(t)[0].GetPullRequest(), "none read yet")

	running := connector.CheckSummary{Checks: []connector.Check{{Name: "test", Status: connector.CheckRunning}}}
	e.poller.send(connector.Update{Target: feature, Checks: running, PullRequest: &connector.PullRequest{
		Number: 142, State: connector.PullRequestOpen, Draft: true,
	}})
	e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{
		Number: 142, State: connector.PullRequestOpen, Draft: true,
	}, Checks: connector.CheckSummary{Checks: []connector.Check{
		{Name: "test", Status: connector.CheckRunning}, {Name: "lint", Status: connector.CheckQueued},
	}}})
	e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{
		Number: 142, State: connector.PullRequestOpen,
	}, Checks: connector.CheckSummary{Overall: connector.CheckFailure}})

	states := e.gitStates(t)
	require.Len(t, states, 3, "checks that sum up the same send no git state")
	assert.True(t, proto.Equal(&hubloov1.PullRequest{
		Number: 142, State: hubloov1.PullRequestState_PULL_REQUEST_STATE_DRAFT,
		Checks: hubloov1.ChecksState_CHECKS_STATE_RUNNING,
	}, states[1].GetPullRequest()), "%v", states[1].GetPullRequest())
	assert.Equal(t, "feat/login", states[1].GetBranch())
	want := &hubloov1.PullRequest{
		Number: 142, State: hubloov1.PullRequestState_PULL_REQUEST_STATE_OPEN,
		Checks: hubloov1.ChecksState_CHECKS_STATE_FAILED,
	}
	assert.True(t, proto.Equal(want, states[2].GetPullRequest()), "%v", states[2].GetPullRequest())
	assert.True(t, proto.Equal(want, e.inspector.PullRequest(ses)))
	assert.Nil(t, e.inspector.PullRequest("ses_unknown"))
	assert.Contains(t, e.shown(t, ses, "git"), "#142")
}

func TestAGitStateKeepsThePullRequestUntilTheBranchChanges(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.tracker.send(gitOn(ses, "feat/login"))
	e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{
		Number: 7, State: connector.PullRequestMerged,
	}, Checks: connector.CheckSummary{Overall: connector.CheckSuccess}})

	dirty := gitOn(ses, "feat/login")
	dirty.Git.Added = 40
	e.tracker.send(dirty)
	e.tracker.send(gitOn(ses, "main"))

	states := e.gitStates(t)
	require.Len(t, states, 4)
	assert.Equal(t, int32(40), states[2].GetAdded())
	assert.Equal(t, hubloov1.PullRequestState_PULL_REQUEST_STATE_MERGED, states[2].GetPullRequest().GetState())
	assert.Equal(t, hubloov1.ChecksState_CHECKS_STATE_SUCCEEDED, states[2].GetPullRequest().GetChecks())
	assert.Nil(t, states[3].GetPullRequest(), "the default branch has no pull request")
	assert.Nil(t, e.inspector.PullRequest(ses))
}

func TestAGitStateLeftUnjournaledIsSentAgain(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.store.setFail(true)
	e.tracker.send(gitOn(ses, "feat/login"))
	e.store.setFail(false)

	e.poller.send(connector.Update{Target: feature})

	require.Len(t, e.gitStates(t), 1)
	assert.Equal(t, "feat/login", e.gitStates(t)[0].GetBranch())
}

func TestADraftShowsAsOneInTheInspector(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.tracker.send(gitOn(ses, "feat/login"))

	e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{
		Number: 3, State: connector.PullRequestOpen, Draft: true,
	}})

	assert.Contains(t, e.shown(t, ses, "git"), "TONE_SECONDARY")
}

// merges records the sessions OnMerged names.
type merges struct {
	mu    sync.Mutex
	names []string
}

func (m *merges) record(userID, sessionID string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.names = append(m.names, userID+"/"+sessionID)
}

func (m *merges) got() []string {
	m.mu.Lock()
	defer m.mu.Unlock()
	return append([]string(nil), m.names...)
}

func TestASessionThatArchivesOnMergeIsArchivedWhenItsPullRequestMerges(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	m := &merges{}
	e.inspector.OnMerged(m.record)
	e.follow(t, ses, &hubloov1.SessionSettings{Credentials: withToken.GetCredentials(), ArchiveOnMerge: true})
	e.tracker.send(gitOn(ses, "feat/login"))
	open := &connector.PullRequest{Number: 7, State: connector.PullRequestOpen}
	merged := &connector.PullRequest{Number: 7, State: connector.PullRequestMerged}

	e.poller.send(connector.Update{Target: feature, PullRequest: open})
	e.poller.send(connector.Update{Target: feature, PullRequest: merged})
	e.poller.send(connector.Update{Target: feature, PullRequest: merged, Problem: connector.ErrUnavailable})

	assert.Eventually(t, func() bool { return len(m.got()) == 1 }, time.Second, time.Millisecond)
	e.inspector.Close()
	assert.Equal(t, []string{e.owner + "/" + ses}, m.got(), "a merge archives once")
}

func TestASessionIsArchivedOnlyWhenItsSettingsSaySoAndTheMergeIsSeen(t *testing.T) {
	t.Parallel()
	cases := map[string]struct {
		archive bool
		first   connector.PullRequestState
	}{
		"not asked":          {false, connector.PullRequestOpen},
		"merged already":     {true, connector.PullRequestMerged},
		"closed, not merged": {true, connector.PullRequestClosed},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			e := newEnv(t)
			m := &merges{}
			e.inspector.OnMerged(m.record)
			e.follow(t, ses, &hubloov1.SessionSettings{Credentials: withToken.GetCredentials(), ArchiveOnMerge: c.archive})
			e.tracker.send(gitOn(ses, "feat/login"))

			e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{Number: 7, State: c.first}})
			e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{Number: 7, State: connector.PullRequestMerged, Title: "x"}})

			e.inspector.Close()
			assert.Empty(t, m.got())
		})
	}
}

// archivingOnMerge is a session followed with a credential and archive_on_merge, its pull request
// open on feat/login, whose merges m records.
func archivingOnMerge(t *testing.T, e *env, m *merges) {
	t.Helper()
	e.inspector.OnMerged(m.record)
	e.follow(t, ses, &hubloov1.SessionSettings{Credentials: withToken.GetCredentials(), ArchiveOnMerge: true})
	e.tracker.send(gitOn(ses, "feat/login"))
	e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{Number: 7, State: connector.PullRequestOpen}})
}

func TestABranchLeftAfterItsMergeArchivesTheSession(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	m := &merges{}
	archivingOnMerge(t, e, m)
	e.github.answer(&connector.PullRequest{Number: 7, State: connector.PullRequestMerged}, nil)

	// gh pr merge --delete-branch: the branch moves to main before the poller sees the merge.
	e.tracker.send(gitOn(ses, "main"))
	e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{Number: 7, State: connector.PullRequestMerged}})

	assert.Eventually(t, func() bool { return len(m.got()) == 1 }, time.Second, time.Millisecond)
	e.inspector.Close()
	assert.Equal(t, []string{e.owner + "/" + ses}, m.got())
	assert.Equal(t, 1, e.github.looks())
}

func TestABranchLeftWhileItsPullRequestStaysOpenArchivesNothing(t *testing.T) {
	t.Parallel()
	cases := map[string]struct {
		pr  *connector.PullRequest
		err error
	}{
		"still open": {&connector.PullRequest{State: connector.PullRequestOpen}, nil},
		"none":       {nil, nil},
		"unreadable": {nil, errBoom},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			e := newEnv(t)
			m := &merges{}
			archivingOnMerge(t, e, m)
			e.github.answer(c.pr, c.err)

			e.tracker.send(gitOn(ses, "feat/other"))

			assert.Eventually(t, func() bool { return e.github.looks() == 1 }, time.Second, time.Millisecond)
			e.inspector.Close()
			assert.Empty(t, m.got())
		})
	}
}

func TestOnlyASessionThatArchivesOnMergeLooksAtTheBranchItLeft(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.tracker.send(gitOn(ses, "feat/login"))
	e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{State: connector.PullRequestOpen}})

	e.tracker.send(gitOn(ses, "main"))
	e.inspector.Close()

	assert.Zero(t, e.github.looks())
}

func TestTheArchiveOnMergeWaitsForTheTurnToEnd(t *testing.T) {
	t.Parallel()
	for name, end := range map[string]executor.Update{
		"turn ended": executor.TurnEnded{},
		"waiting":    executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_WAITING},
		"exited":     executor.Exited{Reason: executor.ExitDone},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			e := newEnv(t)
			m := &merges{}
			archivingOnMerge(t, e, m)
			e.inspector.Apply(t.Context(), e.owner, ses, executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_WORKING})

			e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{Number: 7, State: connector.PullRequestMerged}})
			e.inspector.Apply(t.Context(), e.owner, ses, toolCall("b1", "Bash", `{"command":"ls"}`, succeeded))
			during := len(m.got())
			e.inspector.Apply(t.Context(), e.owner, ses, end)
			e.inspector.Apply(t.Context(), e.owner, ses, executor.TurnEnded{})

			assert.Eventually(t, func() bool { return len(m.got()) == 1 }, time.Second, time.Millisecond)
			e.inspector.Close()
			assert.Zero(t, during, "the agent at work is not cut off")
			assert.Len(t, m.got(), 1)
		})
	}
}

func TestAnAgentWaitingForAnAnswerIsNotCutOffByTheArchive(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	m := &merges{}
	archivingOnMerge(t, e, m)
	question := &hubloov1.PermissionRequest{RequestId: "per_1"}
	e.inspector.Apply(t.Context(), e.owner, ses, executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_WORKING})
	e.inspector.Apply(t.Context(), e.owner, ses, executor.PermissionPending{Request: question})
	e.inspector.Apply(t.Context(), e.owner, ses, executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_WAITING})

	e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{Number: 7, State: connector.PullRequestMerged}})
	e.inspector.Apply(t.Context(), e.owner, ses, executor.PermissionResolved{Request: question})
	e.inspector.Apply(t.Context(), e.owner, ses, executor.PermissionResolved{Request: question})
	asked := len(m.got())
	e.inspector.Apply(t.Context(), e.owner, ses, executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_WAITING})

	assert.Eventually(t, func() bool { return len(m.got()) == 1 }, time.Second, time.Millisecond)
	e.inspector.Close()
	assert.Zero(t, asked)
}

func TestNoMergeIsReportedOnceClosed(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	m := &merges{}
	e.inspector.OnMerged(m.record)
	e.follow(t, ses, &hubloov1.SessionSettings{Credentials: withToken.GetCredentials(), ArchiveOnMerge: true})
	e.tracker.send(gitOn(ses, "feat/login"))
	e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{State: connector.PullRequestOpen}})
	pullChanged := e.poller.fn

	e.inspector.Close()
	pullChanged(connector.Update{Target: feature, PullRequest: &connector.PullRequest{State: connector.PullRequestMerged}})

	assert.Empty(t, m.got())
	assert.ErrorIs(t, e.inspector.Follow(t.Context(), e.owner, &hubloov1.Session{Id: "ses_2"}), inspector.ErrClosed)
}

func TestFollowingWatchesTheFolderOfTheSessionOnce(t *testing.T) {
	t.Parallel()
	e := newEnv(t)

	e.follow(t, ses, nil)
	e.follow(t, ses, nil)
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, &hubloov1.Session{Id: ses, Cwd: "/elsewhere"}))
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, &hubloov1.Session{Id: "ses_2"}))

	assert.Equal(t, 1, e.tracker.tracks)
	assert.Equal(t, map[string]string{ses: "/work"}, e.tracker.tracked,
		"following again keeps the folder the agent moved to")
}

func TestASessionInAWorksiteIsFollowedThere(t *testing.T) {
	t.Parallel()
	e := newEnv(t)

	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, &hubloov1.Session{
		Id: ses, Cwd: "/work", Worksite: &hubloov1.Worksite{Provider: "colony", Name: "ses-one", Dir: "/colony/envs/ses-one"},
	}))
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, &hubloov1.Session{
		Id: "ses_2", Cwd: "/work", Worksite: &hubloov1.Worksite{Provider: "colony", Dir: "/colony/envs/gone", Released: true},
	}))

	assert.Equal(t, map[string]string{ses: "/colony/envs/ses-one", "ses_2": "/work"}, e.tracker.tracked,
		"a worksite let go is no longer there to follow")
}

func TestTheFolderFollowsTheAgent(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)

	e.inspector.Apply(t.Context(), e.owner, ses, executor.CwdChanged{Cwd: "/work/.worktrees/login"})
	e.inspector.Apply(t.Context(), e.owner, ses, executor.CwdChanged{Cwd: "/work/.worktrees/login"})
	e.inspector.Apply(t.Context(), e.owner, "ses_other", executor.CwdChanged{Cwd: "/other"})
	e.tracker.trackErr = errBoom
	e.inspector.Apply(t.Context(), e.owner, ses, executor.CwdChanged{Cwd: "/gone"})

	assert.Equal(t, 2, e.tracker.tracks)
	assert.Equal(t, map[string]string{ses: "/work/.worktrees/login"}, e.tracker.tracked)
}

func TestAFolderThatCannotBeWatchedStillFollowsTheAgent(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.tracker.trackErr = errBoom

	err := e.inspector.Follow(t.Context(), e.owner, &hubloov1.Session{Id: ses, Cwd: "/gone"})
	e.inspector.Apply(t.Context(), e.owner, ses, executor.Usage{ContextTokens: 1, ContextWindow: 2})

	require.ErrorIs(t, err, errBoom)
	assert.Contains(t, e.shown(t, ses, "context"), "fraction:0.5")
}

func TestUnfollowingStopsTheGitStateAndThePullRequest(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.tracker.send(gitOn(ses, "feat/login"))

	e.inspector.Unfollow(ses)
	e.inspector.Unfollow(ses)
	e.tracker.send(gitOn(ses, "feat/other"))

	assert.Equal(t, []string{ses}, e.tracker.untracked)
	watched, watches, _, _ := e.poller.state()
	assert.Empty(t, watched)
	assert.Equal(t, 1, watches)
}

func TestTheActionsGoToTheirModule(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)

	require.NoError(t, e.inspector.Action(t.Context(), e.owner, ses, "actor", "push"))

	assert.Equal(t, 1, e.actor.pushes)
	assert.NotNil(t, e.module(t, ses, "actor").GetView(), "the modules run again after an action")
}

func TestAnActionNobodyOffersIsNotFound(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)

	require.ErrorIs(t, e.inspector.Action(t.Context(), e.owner, ses, "nope", "push"), module.ErrModuleNotFound)
	require.ErrorIs(t, e.inspector.Action(t.Context(), e.owner, ses, "git", "push"), module.ErrModuleNotFound,
		"git is not active outside a repository")
	require.ErrorIs(t, e.inspector.Action(t.Context(), e.owner, ses, "context", "push"), module.ErrActionNotFound)
	require.ErrorIs(t, e.inspector.Action(t.Context(), e.owner, ses, "actor", "pull"), module.ErrActionNotFound)
	require.ErrorIs(t, e.inspector.Action(t.Context(), e.owner, "ses_other", "context", "x"), module.ErrModuleNotFound,
		"a session not followed has no module active")
}

func TestAJournalThatFailsSendsEveryStateAgainNextTime(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)
	e.store.setFail(true)
	e.inspector.Apply(t.Context(), e.owner, ses, executor.Usage{ContextTokens: 1, ContextWindow: 4})

	e.store.setFail(false)
	e.inspector.Apply(t.Context(), e.owner, ses, executor.Tasks{Tasks: []executor.Task{{Subject: "a", Status: "pending"}}})

	assert.Contains(t, e.shown(t, ses, "context"), "fraction:0.25")
	assert.Contains(t, e.shown(t, ses, "tasks"), `text:"a"`)
}

func TestASessionUnfollowedWhileItsFolderIsTrackedIsUntracked(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.tracker.onTrack = func() { e.inspector.Unfollow(ses) }

	e.follow(t, ses, nil)

	assert.Empty(t, e.tracker.tracked, "the Track that ran after the Unfollow is undone")
}

// closeReturns calls Close on a goroutine of its own and returns the channel closed once Close
// returns.
func closeReturns(e *env) <-chan struct{} {
	done := make(chan struct{})
	go func() {
		e.inspector.Close()
		close(done)
	}()
	return done
}

func TestCloseWaitsForAGitStateBeingTaken(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)
	e.projects.block = newBlocker()
	u := gitOn(ses, "feat/login")
	u.Project = nil
	taken := make(chan struct{})
	go func() {
		e.tracker.send(u)
		close(taken)
	}()
	e.projects.block.reached(t)

	done := closeReturns(e)

	assertWaits(t, done)
	close(e.projects.block.release)
	<-taken
	<-done
}

func TestCloseWaitsForAPullRequestBeingTaken(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, withToken)
	e.tracker.send(gitOn(ses, "feat/login"))
	e.actor.block = newBlocker()
	taken := make(chan struct{})
	go func() {
		e.poller.send(connector.Update{Target: feature, PullRequest: &connector.PullRequest{State: connector.PullRequestOpen}})
		close(taken)
	}()
	e.actor.block.reached(t)

	done := closeReturns(e)

	assertWaits(t, done)
	close(e.actor.block.release)
	<-taken
	<-done
}

func TestCloseWaitsForTheLastLookAtABranch(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	archivingOnMerge(t, e, &merges{})
	e.github.block = newBlocker()
	e.tracker.send(gitOn(ses, "main"))
	e.github.block.reached(t)

	done := closeReturns(e)

	assertWaits(t, done)
	close(e.github.block.release)
	<-done
}

// assertWaits checks that done stays open a while.
func assertWaits(t *testing.T, done <-chan struct{}) {
	t.Helper()
	select {
	case <-done:
		t.Fatal("Close returned while an update was being taken")
	case <-time.After(50 * time.Millisecond):
	}
}

func TestASessionUnfollowedWhileItsModulesRunJournalsNothing(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)
	e.actor.block = newBlocker()
	applied := make(chan struct{})
	go func() {
		e.inspector.Apply(context.Background(), e.owner, ses, executor.Usage{ContextTokens: 1, ContextWindow: 4})
		close(applied)
	}()
	e.actor.block.reached(t)

	e.inspector.Unfollow(ses)
	close(e.actor.block.release)
	<-applied

	assert.Empty(t, e.journal(t))
}

func TestUnfollowWaitsForTheStatesBeingJournaled(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)
	block := newBlocker()
	e.store.mu.Lock()
	e.store.block = block
	e.store.mu.Unlock()
	applied := make(chan struct{})
	go func() {
		e.inspector.Apply(context.Background(), e.owner, ses, executor.Usage{ContextTokens: 1, ContextWindow: 4})
		close(applied)
	}()
	block.reached(t)

	unfollowed := make(chan struct{})
	go func() {
		e.inspector.Unfollow(ses)
		close(unfollowed)
	}()
	select {
	case <-unfollowed:
		t.Fatal("Unfollow returned while the states of the session were being journaled")
	case <-time.After(50 * time.Millisecond):
	}
	close(block.release)
	<-unfollowed
	<-applied

	journaled := len(e.journal(t))
	assert.NotZero(t, journaled)
	e.inspector.Apply(context.Background(), e.owner, ses, executor.Usage{ContextTokens: 2, ContextWindow: 4})
	assert.Len(t, e.journal(t), journaled, "nothing of the session is journaled once unfollowed")
}
