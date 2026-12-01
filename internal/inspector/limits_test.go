package inspector_test

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

var halfSession = executor.Limits{Limits: []executor.Limit{
	{Kind: "five_hour", Fraction: 0.5, Reset: epoch.Add(2 * time.Hour), Status: executor.LimitAllowed},
}}

// limitsShown tells whether the limits block of a session shows the session limit.
func (e *env) limitsShown(t *testing.T, sessionID string) func() bool {
	t.Helper()
	return func() bool { return e.module(t, sessionID, "limits").GetView() != nil }
}

func TestTheLimitsOneSessionReportsShowInTheOthersTheAppShows(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, "ses_1", nil)
	e.follow(t, "ses_2", nil)
	e.follow(t, "ses_3", nil)
	e.inspector.View("ses_2", true)

	e.inspector.Apply(t.Context(), e.owner, "ses_1", halfSession)

	assert.Contains(t, e.shown(t, "ses_1", "limits"), `label:"Session"`)
	assert.Contains(t, e.shown(t, "ses_2", "limits"), `label:"Session"`, "a session shown follows the account")
	assert.Nil(t, e.module(t, "ses_3", "limits"), "a session not shown waits until it is")

	e.inspector.View("ses_3", true)

	require.Eventually(t, e.limitsShown(t, "ses_3"), 5*time.Second, 10*time.Millisecond)
}

func TestTheLimitsShowAfterARestartBeforeAnyAgentReportsThem(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, "ses_1", nil)
	e.inspector.Apply(t.Context(), e.owner, "ses_1", halfSession)
	e.inspector.Close()

	e.inspector = e.restart()
	e.follow(t, "ses_2", nil)
	e.inspector.View("ses_2", true)

	require.Eventually(t, e.limitsShown(t, "ses_2"), 5*time.Second, 10*time.Millisecond)
	assert.Contains(t, e.shown(t, "ses_2", "limits"), "fraction:0.5")
}

func TestLimitsThatCannotBeReadAreReadAgainByTheNextSessionFollowed(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, "ses_1", nil)
	e.inspector.Apply(t.Context(), e.owner, "ses_1", halfSession)
	e.inspector.Close()
	e.inspector = e.restart()

	e.limits.setFail(true)
	e.follow(t, "ses_2", nil)
	e.limits.setFail(false)
	e.follow(t, "ses_3", nil)
	e.inspector.View("ses_3", true)

	require.Eventually(t, e.limitsShown(t, "ses_3"), 5*time.Second, 10*time.Millisecond)
}

func TestLimitsThatCannotBeKeptShowAllTheSame(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)
	e.limits.setFail(true)

	e.inspector.Apply(t.Context(), e.owner, ses, halfSession)

	assert.Contains(t, e.shown(t, ses, "limits"), `label:"Session"`)
}

func TestTheLimitsAnAgentReportsWinOverThoseKept(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	require.NoError(t, e.limits.Put(t.Context(), e.owner, "", []executor.Limit{{Kind: "five_hour", Fraction: 0.9}}))
	e.follow(t, ses, nil)

	e.inspector.Apply(t.Context(), e.owner, ses, halfSession)
	e.follow(t, "ses_2", nil)
	e.inspector.View("ses_2", true)

	require.Eventually(t, e.limitsShown(t, "ses_2"), 5*time.Second, 10*time.Millisecond)
	assert.Contains(t, e.shown(t, "ses_2", "limits"), "fraction:0.5")
}

func TestAnAccountWithoutLimitsLeavesTheBlockAsTheAppHoldsIt(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)
	e.tracker.send(gitOn(ses, "feat/login"))

	e.inspector.View(ses, true)
	e.inspector.Close()

	assert.NotEmpty(t, e.shown(t, ses, "git"))
	assert.Nil(t, e.module(t, ses, "limits"))
}

func TestAnAPIKeySessionShowsNoLimits(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, "ses_login", nil)
	e.inspector.Apply(t.Context(), e.owner, "ses_login", halfSession)
	e.follow(t, "ses_key", &hubloov1.SessionSettings{Env: map[string]string{"ANTHROPIC_API_KEY": "sk-secret"}})
	e.follow(t, "ses_proxy", &hubloov1.SessionSettings{
		ClaudeSettingsJson: `{"env":{"ANTHROPIC_BASE_URL":"https://proxy.example"}}`,
	})
	e.follow(t, "ses_token", &hubloov1.SessionSettings{Env: map[string]string{"ANTHROPIC_AUTH_TOKEN": "tok"}})

	e.inspector.Apply(t.Context(), e.owner, "ses_key", executor.Limits{Limits: []executor.Limit{{Kind: "five_hour", Fraction: 0.99}}})
	for _, id := range []string{"ses_key", "ses_proxy", "ses_token"} {
		// The modules run at once, the limits of the account among them were they shared.
		e.inspector.Apply(t.Context(), e.owner, id, executor.Tasks{Tasks: []executor.Task{{Subject: "a", Status: "pending"}}})
	}

	for _, id := range []string{"ses_key", "ses_proxy", "ses_token"} {
		assert.NotEmpty(t, e.shown(t, id, "tasks"))
		assert.Empty(t, e.shown(t, id, "limits"), "%s has no subscription", id)
	}
	assert.Contains(t, e.shown(t, "ses_login", "limits"), "fraction:0.5", "what an API session says is not the account's")
	kept, err := e.limits.Get(t.Context(), e.owner, "")
	require.NoError(t, err)
	require.Len(t, kept, 1)
	assert.InDelta(t, 0.5, kept[0].Fraction, 0, "no limit of an API session is kept")
}

func TestTwoConfigDirsKeepTheirLimitsApart(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	personal := &hubloov1.SessionSettings{Env: map[string]string{"CLAUDE_CONFIG_DIR": "/Users/me/.claude-personal"}}
	work := &hubloov1.SessionSettings{Env: map[string]string{"CLAUDE_CONFIG_DIR": "/Users/me/.claude-work"}}
	e.follow(t, "ses_personal", personal)
	e.follow(t, "ses_work", work)
	e.inspector.Apply(t.Context(), e.owner, "ses_personal", halfSession)
	e.inspector.Apply(t.Context(), e.owner, "ses_work", executor.Limits{Limits: []executor.Limit{{Kind: "five_hour", Fraction: 0.9}}})
	e.inspector.Close()

	e.inspector = e.restart()
	e.follow(t, "ses_work_2", &hubloov1.SessionSettings{ClaudeSettingsJson: `{"env":{"CLAUDE_CONFIG_DIR":"/Users/me/.claude-work"}}`})
	e.follow(t, "ses_default", nil)
	e.inspector.View("ses_default", true)
	e.inspector.View("ses_work_2", true)

	require.Eventually(t, e.limitsShown(t, "ses_work_2"), 5*time.Second, 10*time.Millisecond)
	assert.Contains(t, e.shown(t, "ses_personal", "limits"), "fraction:0.5")
	assert.Contains(t, e.shown(t, "ses_work", "limits"), "fraction:0.9")
	assert.Contains(t, e.shown(t, "ses_work_2", "limits"), "fraction:0.9", "the config dir names the account")
	assert.Nil(t, e.module(t, "ses_default", "limits"), "the default login reported nothing")
}
