package github_test

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/connector"
	"github.com/hubloo/hubloo/internal/connector/connectortest"
	"github.com/hubloo/hubloo/internal/connector/github"
)

var (
	repo = connector.RepoRef{Host: "github.com", Owner: "hubloo", Name: "hubloo"}
	tok  = connector.NewCredential("ghu_token")
)

// clock is a clock the test moves by hand.
type clock struct {
	mu  sync.Mutex
	now time.Time
}

func (c *clock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

func (c *clock) After(time.Duration) <-chan time.Time { return nil }

func (c *clock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.now = c.now.Add(d)
}

// request is a GraphQL request the server received.
type request struct {
	Query     string         `json:"query"`
	Variables map[string]any `json:"variables"`
	auth      string
	agent     string
}

// reply is what the server answers: a fixture of testdata, a status and headers.
type reply struct {
	fixture string
	status  int
	headers map[string]string
}

type server struct {
	t        *testing.T
	srv      *httptest.Server
	mu       sync.Mutex
	requests []request
	replies  func(r request) reply
}

func newServer(t *testing.T, replies func(r request) reply) *server {
	t.Helper()
	s := &server{t: t, replies: replies}
	s.srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		assert.Equal(t, http.MethodPost, r.Method)
		assert.Equal(t, "/graphql", r.URL.Path)
		var req request
		assert.NoError(t, json.NewDecoder(r.Body).Decode(&req))
		req.auth, req.agent = r.Header.Get("Authorization"), r.Header.Get("User-Agent")
		s.mu.Lock()
		s.requests = append(s.requests, req)
		s.mu.Unlock()

		rep := s.replies(req)
		for k, v := range rep.headers {
			w.Header().Set(k, v)
		}
		w.Header().Set("Content-Type", "application/json")
		if rep.status != 0 {
			w.WriteHeader(rep.status)
		}
		if rep.fixture != "" {
			data, err := os.ReadFile(filepath.Join("testdata", rep.fixture))
			assert.NoError(t, err)
			_, _ = w.Write(data)
		}
	}))
	t.Cleanup(s.srv.Close)
	return s
}

func (s *server) count() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.requests)
}

func (s *server) last() request {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.requests[len(s.requests)-1]
}

func fixture(name string) func(request) reply {
	return func(request) reply { return reply{fixture: name} }
}

type pullsAndChecks interface {
	connector.PullRequests
	connector.Checks
}

func newConnector(t *testing.T, s *server, c *clock) pullsAndChecks {
	t.Helper()
	conn := github.NewWithOptions(github.Options{BaseURL: s.srv.URL + "/", HTTPClient: s.srv.Client(), Clock: c}, zerolog.Nop())
	both, ok := conn.(pullsAndChecks)
	require.True(t, ok)
	return both
}

func newClock() *clock { return &clock{now: time.Date(2026, 11, 30, 9, 0, 0, 0, time.UTC)} }

func TestGitHubPassesTheContract(t *testing.T) {
	conn := github.New(config.Config{GitHubClientID: "Ov23liClient"}, zerolog.Nop())

	connectortest.Run(t, conn)
	assert.Equal(t, github.ID, conn.ID())
	assert.Equal(t, "GitHub", conn.Name())
	assert.Equal(t, []string{"github.com"}, conn.Hosts())
	flow, ok := conn.Auth().(connector.DeviceFlow)
	require.True(t, ok)
	assert.Equal(t, "Ov23liClient", flow.ClientID)
	assert.Equal(t, "github", flow.CredentialKey())
	assert.Equal(t, []string{"repo"}, flow.Scopes)
	for _, permission := range flow.Permissions {
		assert.True(t, strings.HasSuffix(permission, ":read"), permission)
	}
}

func TestForBranchReadsTheOpenPullRequestAndItsChecksInOneRequest(t *testing.T) {
	s := newServer(t, fixture("pr_open.json"))
	conn := newConnector(t, s, newClock())

	pr, err := conn.ForBranch(t.Context(), tok, repo, "feat/connectors")
	require.NoError(t, err)
	checks, err := conn.ForCommit(t.Context(), tok, repo, pr.HeadSHA)
	require.NoError(t, err)

	assert.Equal(t, &connector.PullRequest{
		Number:     42,
		Title:      "Feat: poll the pull requests",
		URL:        "https://github.com/hubloo/hubloo/pull/42",
		State:      connector.PullRequestOpen,
		HeadSHA:    "8f3c2a1d9e7b6a5c4d3e2f1a0b9c8d7e6f5a4b3c",
		BaseBranch: "main",
	}, pr)
	require.Equal(t, 1, s.count(), "the checks come with the pull request")
	req := s.last()
	assert.Equal(t, "Bearer ghu_token", req.auth)
	assert.True(t, strings.HasPrefix(req.agent, "hubloo/"))
	assert.Contains(t, req.Query, "query PullRequestForBranch")
	assert.Equal(t, map[string]any{"owner": "hubloo", "name": "hubloo", "branch": "feat/connectors"}, req.Variables)

	job := func(n int) string { return "https://github.com/hubloo/hubloo/actions/runs/1/job/" + strconv.Itoa(n) }
	assert.Equal(t, connector.CheckSummary{Provider: "GitHub", Checks: []connector.Check{
		{Name: "e2e", Status: connector.CheckFailure, Duration: 30 * time.Minute, URL: job(17)},
		{Name: "license/cla", Status: connector.CheckFailure, URL: "https://cla.example/hubloo"},
		{Name: "test-go", Status: connector.CheckFailure, Duration: 210 * time.Second, URL: job(12)},
		{Name: "deploy-preview", Status: connector.CheckCancelled, Duration: 20 * time.Second, URL: job(16)},
		{Name: "ci/circleci: build", Status: connector.CheckRunning, URL: "https://circleci.com/gh/hubloo/hubloo/1"},
		{Name: "test-swift", Status: connector.CheckRunning, URL: job(13)},
		{Name: "release", Status: connector.CheckQueued, URL: job(14)},
		{Name: "required/review", Status: connector.CheckQueued},
		{Name: "codecov/patch", Status: connector.CheckSuccess, URL: "https://app.codecov.io/gh/hubloo/hubloo/pull/42"},
		{Name: "lint", Status: connector.CheckSuccess, Duration: 72 * time.Second, URL: job(11)},
		{Name: "docs", Status: connector.CheckSkipped, URL: job(15)},
	}, Total: 11, Overall: connector.CheckFailure}, checks)
}

func TestForCommitQueriesOnceTheCacheExpires(t *testing.T) {
	s := newServer(t, func(r request) reply {
		if strings.Contains(r.Query, "query ChecksForCommit") {
			return reply{fixture: "commit_checks.json"}
		}
		return reply{fixture: "pr_open.json"}
	})
	c := newClock()
	conn := newConnector(t, s, c)
	pr, err := conn.ForBranch(t.Context(), tok, repo, "feat/connectors")
	require.NoError(t, err)

	other, err := conn.ForCommit(t.Context(), connector.NewCredential("another"), repo, pr.HeadSHA)
	require.NoError(t, err)
	require.Equal(t, 2, s.count(), "another token has its own cache")
	assert.Equal(t, map[string]any{"owner": "hubloo", "name": "hubloo", "sha": pr.HeadSHA}, s.last().Variables)

	c.Advance(github.DefaultCacheTTL)
	checks, err := conn.ForCommit(t.Context(), tok, repo, pr.HeadSHA)
	require.NoError(t, err)

	assert.Equal(t, 3, s.count())
	assert.Equal(t, other, checks)
	assert.Equal(t, []connector.Check{
		{Name: "integration", Status: connector.CheckQueued, URL: "https://github.com/hubloo/hubloo/actions/runs/1/job/22"},
		{Name: "build", Status: connector.CheckSuccess, Duration: 2 * time.Minute, URL: "https://github.com/hubloo/hubloo/actions/runs/1/job/21"},
	}, checks.Checks)
	_, err = conn.ForCommit(t.Context(), tok, repo, pr.HeadSHA)
	require.NoError(t, err)
	assert.Equal(t, 3, s.count(), "a commit read alone is kept too")
}

func TestForBranchReadsMergedAndClosedPullRequests(t *testing.T) {
	for fixtureName, want := range map[string]connector.PullRequestState{
		"pr_merged.json": connector.PullRequestMerged,
		"pr_closed.json": connector.PullRequestClosed,
	} {
		s := newServer(t, fixture(fixtureName))
		conn := newConnector(t, s, newClock())

		pr, err := conn.ForBranch(t.Context(), tok, repo, "done")
		require.NoError(t, err)
		require.NotNil(t, pr)
		assert.Equal(t, want, pr.State, fixtureName)
		checks, err := conn.ForCommit(t.Context(), tok, repo, pr.HeadSHA)
		require.NoError(t, err)
		assert.Equal(t, "GitHub", checks.Provider)
		assert.Equal(t, 1, s.count(), fixtureName)
	}
}

func TestForBranchReadsADraft(t *testing.T) {
	s := newServer(t, fixture("pr_draft.json"))
	conn := newConnector(t, s, newClock())

	pr, err := conn.ForBranch(t.Context(), tok, repo, "draft")
	require.NoError(t, err)
	require.NotNil(t, pr)
	assert.Equal(t, connector.PullRequestOpen, pr.State)
	assert.True(t, pr.Draft)
	assert.Contains(t, s.last().Query, "isDraft")
}

func TestForBranchAnswersNilWithoutAPullRequestOfTheRepository(t *testing.T) {
	for _, rep := range []reply{
		{fixture: "pr_none.json"},
		{fixture: "pr_fork.json"},
		{fixture: "repo_not_found.json"},
		{status: http.StatusNotFound, fixture: "bad_credentials.json"},
		{status: http.StatusOK, fixture: "commit_missing.json"},
	} {
		conn := newConnector(t, newServer(t, func(request) reply { return rep }), newClock())

		pr, err := conn.ForBranch(t.Context(), tok, repo, "feat/x")

		require.NoError(t, err, rep.fixture)
		assert.Nil(t, pr, rep.fixture)
	}
}

func TestForCommitAnswersNoChecksForAnUnknownCommit(t *testing.T) {
	for _, rep := range []reply{
		{fixture: "commit_missing.json"},
		{fixture: "repo_not_found.json"},
		{fixture: "pr_none.json"},
	} {
		conn := newConnector(t, newServer(t, func(request) reply { return rep }), newClock())

		checks, err := conn.ForCommit(t.Context(), tok, repo, "deadbeef")

		require.NoError(t, err, rep.fixture)
		assert.Equal(t, connector.CheckSummary{Provider: "GitHub"}, checks, rep.fixture)
	}
}

func TestRefusedCredentials(t *testing.T) {
	s := newServer(t, func(request) reply { return reply{status: http.StatusUnauthorized, fixture: "bad_credentials.json"} })
	conn := newConnector(t, s, newClock())

	_, err := conn.ForBranch(t.Context(), tok, repo, "x")
	require.ErrorIs(t, err, connector.ErrUnauthorized)
	_, err = conn.ForCommit(t.Context(), tok, repo, "x")
	require.ErrorIs(t, err, connector.ErrUnauthorized)
	_, err = conn.ForBranch(t.Context(), connector.Credential{}, repo, "x")
	require.ErrorIs(t, err, connector.ErrUnauthorized)
	assert.Equal(t, 2, s.count(), "no request without a token")
}

func TestAMissingPermissionIsForbidden(t *testing.T) {
	conn := newConnector(t, newServer(t, fixture("forbidden.json")), newClock())

	_, err := conn.ForBranch(t.Context(), tok, repo, "x")

	require.ErrorIs(t, err, connector.ErrForbidden)
}

func TestABare403BacksOffAMinuteThenResumes(t *testing.T) {
	c := newClock()
	var refused atomic.Bool
	refused.Store(true)
	s := newServer(t, func(request) reply {
		if refused.Load() {
			return reply{status: http.StatusForbidden, fixture: "secondary_rate_limit.json", headers: map[string]string{
				"X-RateLimit-Remaining": "4321", "X-RateLimit-Reset": strconv.FormatInt(c.Now().Add(time.Hour).Unix(), 10),
			}}
		}
		return reply{fixture: "pr_open.json"}
	})
	conn := newConnector(t, s, c)

	_, err := conn.ForBranch(t.Context(), tok, repo, "x")
	var limited *connector.RateLimitError
	require.ErrorAs(t, err, &limited)
	assert.True(t, c.Now().Add(time.Minute).Equal(limited.Reset), "a secondary limit, not the reset of the window")
	refused.Store(false)
	c.Advance(59 * time.Second)
	_, err = conn.ForBranch(t.Context(), tok, repo, "x")
	require.ErrorIs(t, err, connector.ErrRateLimited)
	require.Equal(t, 1, s.count())

	c.Advance(time.Second)
	pr, err := conn.ForBranch(t.Context(), tok, repo, "x")

	require.NoError(t, err)
	assert.NotNil(t, pr)
}

func TestRateLimitedAnswersWaitForTheReset(t *testing.T) {
	c := newClock()
	reset := c.Now().Add(20 * time.Minute).Truncate(time.Second)
	for _, tc := range []struct {
		name  string
		rep   reply
		until time.Time
	}{
		{"primary", reply{status: http.StatusForbidden, fixture: "rate_limited.json", headers: map[string]string{
			"X-RateLimit-Remaining": "0", "X-RateLimit-Reset": strconv.FormatInt(reset.Unix(), 10),
		}}, reset},
		{"secondary", reply{status: http.StatusForbidden, headers: map[string]string{"Retry-After": "30"}}, c.Now().Add(30 * time.Second)},
		{"too many", reply{status: http.StatusTooManyRequests}, c.Now().Add(time.Minute)},
		{"graphql", reply{fixture: "rate_limited.json"}, c.Now().Add(time.Minute)},
	} {
		s := newServer(t, func(request) reply { return tc.rep })
		conn := newConnector(t, s, c)

		_, err := conn.ForBranch(t.Context(), tok, repo, "x")
		var limited *connector.RateLimitError
		require.ErrorAs(t, err, &limited, tc.name)
		assert.True(t, tc.until.Equal(limited.Reset), tc.name)
		_, err = conn.ForCommit(t.Context(), tok, repo, "sha")
		require.ErrorIs(t, err, connector.ErrRateLimited, tc.name)
		assert.Equal(t, 1, s.count(), "%s: no request until the reset", tc.name)
	}
}

func TestALowRemainingWaitsForTheReset(t *testing.T) {
	c := newClock()
	reset := c.Now().Add(10 * time.Minute)
	var remaining atomic.Int64
	remaining.Store(10)
	s := newServer(t, func(request) reply {
		return reply{fixture: "pr_none.json", headers: map[string]string{
			"X-RateLimit-Remaining": strconv.FormatInt(remaining.Load(), 10),
			"X-RateLimit-Reset":     strconv.FormatInt(reset.Unix(), 10),
		}}
	})
	conn := newConnector(t, s, c)

	_, err := conn.ForBranch(t.Context(), tok, repo, "x")
	require.NoError(t, err)
	_, err = conn.ForBranch(t.Context(), tok, repo, "x")
	require.ErrorIs(t, err, connector.ErrRateLimited)
	_, err = conn.ForBranch(t.Context(), connector.NewCredential("another"), repo, "x")
	require.NoError(t, err, "the rate limit belongs to a token")
	assert.Equal(t, 2, s.count())

	remaining.Store(5000)
	c.Advance(10 * time.Minute)
	_, err = conn.ForBranch(t.Context(), tok, repo, "x")
	require.NoError(t, err)
	_, err = conn.ForBranch(t.Context(), tok, repo, "x")
	require.NoError(t, err)
	assert.Equal(t, 4, s.count())
}

func TestALowRemainingWithoutResetKeepsGoing(t *testing.T) {
	s := newServer(t, func(request) reply {
		return reply{fixture: "pr_none.json", headers: map[string]string{"X-RateLimit-Remaining": "1"}}
	})
	conn := newConnector(t, s, newClock())

	for range 2 {
		_, err := conn.ForBranch(t.Context(), tok, repo, "x")
		require.NoError(t, err)
	}
}

func TestOtherFailuresAreWrapped(t *testing.T) {
	for _, tc := range []struct {
		rep  reply
		want string
	}{
		{reply{status: http.StatusBadGateway}, "github answered 502"},
		{reply{fixture: "query_error.json"}, "Field 'unknownField' doesn't exist"},
		{reply{fixture: "bad_credentials.json"}, "decode the github data"},
		{reply{status: http.StatusOK}, "decode the github answer"},
	} {
		conn := newConnector(t, newServer(t, func(request) reply { return tc.rep }), newClock())

		_, err := conn.ForBranch(t.Context(), tok, repo, "x")
		require.ErrorContains(t, err, tc.want)
		_, err = conn.ForCommit(t.Context(), tok, repo, "x")
		require.ErrorContains(t, err, tc.want)
		assert.NotErrorIs(t, err, connector.ErrUnauthorized)
	}
}

func TestUnreachableGitHub(t *testing.T) {
	s := newServer(t, fixture("pr_none.json"))
	conn := newConnector(t, s, newClock())
	s.srv.Close()

	_, err := conn.ForBranch(t.Context(), tok, repo, "x")

	require.ErrorContains(t, err, "reach github")
	assert.NotContains(t, err.Error(), "ghu_token")
}

func TestARequestThatCannotBeBuiltFails(t *testing.T) {
	conn := github.NewWithOptions(github.Options{BaseURL: "http://bad host"}, zerolog.Nop())
	pulls, ok := connector.As[connector.PullRequests](conn)
	require.True(t, ok)

	_, err := pulls.ForBranch(t.Context(), tok, repo, "x")

	require.ErrorContains(t, err, "build the github request")
}

func TestModuleProvidesGitHubToTheRegistry(t *testing.T) {
	var registry connector.Registry
	app := fxtest.New(t,
		fx.Supply(config.Config{}, zerolog.Nop()),
		github.Module,
		connector.Module,
		fx.Populate(&registry),
	)
	app.RequireStart()
	defer app.RequireStop()

	c, err := registry.For(repo)

	require.NoError(t, err)
	assert.Equal(t, github.ID, c.ID())
}

func TestForBranchPrefersAnOpenPullRequestToANewerClosedOne(t *testing.T) {
	conn := newConnector(t, newServer(t, fixture("pr_reopened.json")), newClock())

	pr, err := conn.ForBranch(t.Context(), tok, repo, "feat/x")

	require.NoError(t, err)
	require.NotNil(t, pr)
	assert.Equal(t, 44, pr.Number)
	assert.Equal(t, connector.PullRequestOpen, pr.State)
}

func TestForBranchFindsTheOpenPullRequestBehindNewerOnesOfForks(t *testing.T) {
	s := newServer(t, fixture("pr_crowded.json"))
	conn := newConnector(t, s, newClock())

	pr, err := conn.ForBranch(t.Context(), tok, repo, "feat/x")

	require.NoError(t, err)
	require.NotNil(t, pr)
	assert.Equal(t, 46, pr.Number)
	assert.Contains(t, s.last().Query, "states: [OPEN]")
	assert.Contains(t, s.last().Query, "isCrossRepository")
}

func TestForCommitTellsAFailureBeyondTheListedChecks(t *testing.T) {
	conn := newConnector(t, newServer(t, fixture("commit_truncated.json")), newClock())

	checks, err := conn.ForCommit(t.Context(), tok, repo, strings.Repeat("d", 40))

	require.NoError(t, err)
	assert.Len(t, checks.Checks, 100)
	assert.Equal(t, 101, checks.Total)
	assert.True(t, checks.Truncated())
	assert.Equal(t, connector.CheckFailure, checks.Status(), "the failing check is the 101st")
	assert.False(t, checks.Running())
}
