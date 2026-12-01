package doctor_test

import (
	"errors"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/doctor"
	"github.com/hubloo/hubloo/internal/runner"
	runnermocks "github.com/hubloo/hubloo/internal/runner/mocks"
	"github.com/hubloo/hubloo/pkg/kit/cli"
	"github.com/hubloo/hubloo/pkg/kit/system"
	systemmocks "github.com/hubloo/hubloo/pkg/kit/system/mocks"
)

func TestVersionsReadTheRunnerAndClaude(t *testing.T) {
	versions := doctor.Versions(t.Context(),
		checkerSaying(t, healthyClaude, nil), runnerSaying(t, healthyRunner, nil))

	assert.Equal(t, []cli.Component{{Name: "runner", Version: "0.4.0"}, {Name: "claude", Version: "2.1.332"}}, versions)
}

func TestVersionsShowClaudeWithoutARunner(t *testing.T) {
	report := compat.Report{ClaudePath: "/opt/claude", ClaudeVersion: "2.1.332"}

	versions := doctor.Versions(t.Context(),
		checkerSaying(t, report, runner.ErrNotFound), runnerSaying(t, runner.Info{}, runner.ErrNotFound))

	assert.Equal(t, []cli.Component{{Name: "runner", Version: "absent"}, {Name: "claude", Version: "2.1.332"}}, versions)
}

func TestVersionsShowWhatIsAbsent(t *testing.T) {
	versions := doctor.Versions(t.Context(),
		checkerSaying(t, compat.Report{Status: compat.StatusNotFound}, nil),
		runnerSaying(t, runner.Info{Path: "/opt/hubloo-runner"}, errors.New("unreadable")))

	assert.Equal(t, []cli.Component{{Name: "runner", Version: "absent"}, {Name: "claude", Version: "absent"}}, versions)
}

func TestComponentsLookOnTheSystem(t *testing.T) {
	sys := systemmocks.NewSystem(t)
	sys.EXPECT().LookPath("claude").Return("/bin/claude", nil)
	sys.EXPECT().HomeDir().Return("/home/someone", nil)
	sys.EXPECT().EvalSymlinks("/bin/claude").Return("/opt/claude", nil)
	sys.EXPECT().IsExecutable("/opt/claude").Return(true)
	sys.EXPECT().Output(mock.Anything, "/opt/claude", []string{"--version"}).Return([]byte("2.1.332 (Claude Code)\n"), nil)
	sys.EXPECT().Stat("/opt/claude").Return(system.Stamp{}, errors.New("unstamped"))
	runners := runnermocks.NewLocator(t)
	runners.EXPECT().Inspect(mock.Anything).Return(healthyRunner, nil)

	components := doctor.ComponentsOn(t.Context(), sys, runners)

	assert.Equal(t, []cli.Component{{Name: "runner", Version: "0.4.0"}, {Name: "claude", Version: "2.1.332"}}, components)
}

func TestComponentsShowWhatTheSystemLacks(t *testing.T) {
	sys := systemmocks.NewSystem(t)
	sys.EXPECT().LookPath("claude").Return("", errors.New("not found"))
	sys.EXPECT().HomeDir().Return("", errors.New("no home"))
	sys.EXPECT().EvalSymlinks(mock.Anything).Return("", errors.New("missing"))

	components := doctor.ComponentsOn(t.Context(), sys, runnerSaying(t, runner.Info{}, runner.ErrNotFound))

	assert.Equal(t, []cli.Component{{Name: "runner", Version: "absent"}, {Name: "claude", Version: "absent"}}, components)
}

func TestComponentsFailOnABadConfiguration(t *testing.T) {
	t.Setenv("LOG_PRETTY", "maybe")

	_, err := doctor.Components(t.Context())

	require.Error(t, err)
}
