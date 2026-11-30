package runner_test

import (
	"errors"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/runner"
	"github.com/hubloo/hubloo/pkg/kit/system/mocks"
)

var errMissing = errors.New("missing")

func TestLocateTakesTheConfiguredPath(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().IsExecutable("/opt/runner").Return(true)

	got, err := runner.NewLocator(config.Config{RunnerPath: "/opt/runner"}, sys).Locate(t.Context())

	require.NoError(t, err)
	assert.Equal(t, "/opt/runner", got)
}

func TestLocateRefusesAConfiguredPathThatIsNoExecutable(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().IsExecutable("/opt/runner").Return(false)

	_, err := runner.NewLocator(config.Config{RunnerPath: "/opt/runner"}, sys).Locate(t.Context())

	require.ErrorIs(t, err, runner.ErrNotFound)
	assert.Equal(t, "RUNNER_NOT_FOUND", runner.ErrNotFound.Error())
}

func TestLocateLooksUpAConfiguredNameInPath(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().LookPath("my-runner").Return("/usr/bin/my-runner", nil).Once()

	got, err := runner.NewLocator(config.Config{RunnerPath: "my-runner"}, sys).Locate(t.Context())
	require.NoError(t, err)
	assert.Equal(t, "/usr/bin/my-runner", got)

	sys.EXPECT().LookPath("my-runner").Return("", errMissing).Once()
	_, err = runner.NewLocator(config.Config{RunnerPath: "my-runner"}, sys).Locate(t.Context())
	require.ErrorIs(t, err, runner.ErrNotFound)
}

func TestLocatePrefersTheRunnerNextToTheService(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().Executable().Return("/opt/hubloo/bin/hubloo", nil)
	sys.EXPECT().IsExecutable("/opt/hubloo/bin/hubloo-runner").Return(true)

	got, err := runner.NewLocator(config.Config{}, sys).Locate(t.Context())

	require.NoError(t, err)
	assert.Equal(t, "/opt/hubloo/bin/hubloo-runner", got)
}

func TestLocateFallsBackOnPath(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().Executable().Return("/opt/hubloo/bin/hubloo", nil)
	sys.EXPECT().IsExecutable("/opt/hubloo/bin/hubloo-runner").Return(false)
	sys.EXPECT().LookPath("hubloo-runner").Return("/usr/local/bin/hubloo-runner", nil)

	got, err := runner.NewLocator(config.Config{}, sys).Locate(t.Context())

	require.NoError(t, err)
	assert.Equal(t, "/usr/local/bin/hubloo-runner", got)
}

func TestLocateFailsWhenNoRunnerIsAnywhere(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().Executable().Return("", errMissing)
	sys.EXPECT().LookPath("hubloo-runner").Return("", errMissing)

	_, err := runner.NewLocator(config.Config{}, sys).Locate(t.Context())

	require.ErrorIs(t, err, runner.ErrNotFound)
}

func TestInspectReadsTheVersions(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().IsExecutable("/opt/runner").Return(true)
	sys.EXPECT().Output(mock.Anything, "/opt/runner", []string{"--version"}).
		Return([]byte("hubloo-runner 0.4.0 (claude code 2.1.332)\n"), nil)

	got, err := runner.NewLocator(config.Config{RunnerPath: "/opt/runner"}, sys).Inspect(t.Context())

	require.NoError(t, err)
	assert.Equal(t, runner.Info{Path: "/opt/runner", Version: "0.4.0", ClaudeCodeVersion: "2.1.332"}, got)
}

func TestInspectFailsWithoutARunner(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().IsExecutable("/opt/runner").Return(false)

	_, err := runner.NewLocator(config.Config{RunnerPath: "/opt/runner"}, sys).Inspect(t.Context())

	require.ErrorIs(t, err, runner.ErrNotFound)
}

func TestInspectRefusesUnexpectedVersions(t *testing.T) {
	for name, output := range map[string]struct {
		out []byte
		err error
	}{
		"failing": {err: errMissing},
		"garbled": {out: []byte("hubloo-runner dev\n")},
	} {
		t.Run(name, func(t *testing.T) {
			sys := mocks.NewSystem(t)
			sys.EXPECT().IsExecutable("/opt/runner").Return(true)
			sys.EXPECT().Output(mock.Anything, "/opt/runner", []string{"--version"}).Return(output.out, output.err)

			got, err := runner.NewLocator(config.Config{RunnerPath: "/opt/runner"}, sys).Inspect(t.Context())

			require.ErrorIs(t, err, runner.ErrVersionUnreadable)
			assert.Equal(t, "/opt/runner", got.Path)
		})
	}
}
