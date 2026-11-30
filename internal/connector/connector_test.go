package connector_test

import (
	"encoding/json"
	"fmt"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/connector"
	"github.com/hubloo/hubloo/internal/connector/connectortest"
)

func TestParseRepoReadsTheFormsOfARemote(t *testing.T) {
	want := connector.RepoRef{Host: "github.com", Owner: "hubloo", Name: "hubloo"}
	for _, remote := range []string{
		"github.com/hubloo/hubloo",
		"GitHub.com/hubloo/hubloo/",
		"https://github.com/hubloo/hubloo.git",
		"https://user@github.com/hubloo/hubloo",
		"ssh://git@github.com:22/hubloo/hubloo.git",
		"git@github.com:hubloo/hubloo.git",
		"  git@github.com:hubloo/hubloo\n",
	} {
		got, err := connector.ParseRepo(remote)
		require.NoError(t, err, remote)
		assert.Equal(t, want, got, remote)
	}
	nested, err := connector.ParseRepo("gitlab.com/group/sub/project")
	require.NoError(t, err)
	assert.Equal(t, connector.RepoRef{Host: "gitlab.com", Owner: "group/sub", Name: "project"}, nested)
	assert.Equal(t, "gitlab.com/group/sub/project", nested.String())
}

func TestParseRepoRefusesWhatNamesNoRepository(t *testing.T) {
	for _, remote := range []string{"", "github.com", "github.com/hubloo", "github.com//hubloo", "https://%zz/a/b", "/local/folder"} {
		_, err := connector.ParseRepo(remote)
		require.ErrorIs(t, err, connector.ErrInvalidRepo, remote)
	}
}

func TestCredentialNeverPrintsItsSecret(t *testing.T) {
	cred := connector.NewCredential("ghu_secret")
	holder := struct{ Credential connector.Credential }{cred}

	encoded, err := json.Marshal(holder)
	require.NoError(t, err)
	var logs testWriter
	log := zerolog.New(&logs)
	log.Info().Interface("holder", holder).Stringer("cred", cred).Msg("x")

	assert.Equal(t, "ghu_secret", cred.Secret())
	assert.False(t, cred.IsZero())
	assert.True(t, connector.Credential{}.IsZero())
	for _, printed := range []string{
		fmt.Sprint(cred), fmt.Sprintf("%v %+v %#v", holder, holder, holder), string(encoded), logs.String(),
	} {
		assert.NotContains(t, printed, "ghu_secret")
	}
}

type testWriter struct{ data []byte }

func (w *testWriter) Write(p []byte) (int, error) { w.data = append(w.data, p...); return len(p), nil }
func (w *testWriter) String() string              { return string(w.data) }

func TestCredentialFromReadsTheKeyOfTheMethod(t *testing.T) {
	flow := connector.DeviceFlow{Key: "HUBLOO_GITHUB_TOKEN"}

	assert.Equal(t, connector.AuthDeviceFlow, flow.Kind())
	assert.Equal(t, "tok", connector.CredentialFrom(map[string]string{"HUBLOO_GITHUB_TOKEN": "tok"}, flow).Secret())
	assert.True(t, connector.CredentialFrom(map[string]string{"OTHER": "tok"}, flow).IsZero())
}

func TestSortChecksPutsFailuresFirstThenRunningThenSuccesses(t *testing.T) {
	checks := []connector.Check{
		{Name: "lint", Status: connector.CheckSuccess},
		{Name: "docs", Status: connector.CheckSkipped},
		{Name: "build", Status: connector.CheckSuccess},
		{Name: "test", Status: connector.CheckRunning},
		{Name: "e2e", Status: connector.CheckQueued},
		{Name: "vet", Status: connector.CheckFailure},
		{Name: "deploy", Status: connector.CheckCancelled},
		{Name: "race", Status: connector.CheckFailure},
	}

	connector.SortChecks(checks)

	var names []string
	for _, c := range checks {
		names = append(names, c.Name)
	}
	assert.Equal(t, []string{"race", "vet", "deploy", "test", "e2e", "build", "lint", "docs"}, names)
}

func TestCheckSummaryStatus(t *testing.T) {
	summary := func(statuses ...connector.CheckStatus) connector.CheckSummary {
		s := connector.CheckSummary{Provider: "CI"}
		for _, status := range statuses {
			s.Checks = append(s.Checks, connector.Check{Name: string(status), Status: status})
		}
		return s
	}

	assert.Empty(t, summary().Status())
	assert.False(t, summary().Running())
	assert.Equal(t, connector.CheckFailure, summary(connector.CheckRunning, connector.CheckFailure).Status())
	assert.Equal(t, connector.CheckRunning, summary(connector.CheckSuccess, connector.CheckQueued).Status())
	assert.True(t, summary(connector.CheckSuccess, connector.CheckQueued).Running())
	assert.Equal(t, connector.CheckSuccess, summary(connector.CheckSuccess, connector.CheckSkipped).Status())

	overall := summary(connector.CheckSuccess)
	overall.Total, overall.Overall = 2, connector.CheckQueued
	assert.Equal(t, connector.CheckQueued, overall.Status())
	assert.True(t, overall.Running())
	assert.True(t, overall.Truncated())
	assert.False(t, summary(connector.CheckSuccess).Truncated())
}

func TestRateLimitErrorIsErrRateLimited(t *testing.T) {
	err := fmt.Errorf("read: %w", &connector.RateLimitError{Reset: time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)})

	require.ErrorIs(t, err, connector.ErrRateLimited)
	assert.ErrorContains(t, err, "RATE_LIMITED until 2026-11-30T12:00:00Z")
}

func TestTheFakeConnectorsPassTheContract(t *testing.T) {
	connectortest.Run(t, &fake{id: "full", hosts: []string{"x"}})
	connectortest.Run(t, &bare{})
}
