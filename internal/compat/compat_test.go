package compat_test

import (
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/runner"
	runnermocks "github.com/hubloo/hubloo/internal/runner/mocks"
	envmocks "github.com/hubloo/hubloo/internal/userenv/mocks"
	"github.com/hubloo/hubloo/pkg/kit/system"
	"github.com/hubloo/hubloo/pkg/kit/system/mocks"
)

var errMissing = errors.New("missing")

// stamp is the stamp of an executable as installed at first.
var stamp = system.Stamp{Size: 1 << 20, ModTime: time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)}

// machine is a system whose claude, when there is one, is the link /usr/local/bin/claude, and
// whose runner is /opt/hubloo-runner.
func machine(t *testing.T, claudeOutput string) *mocks.System {
	t.Helper()
	sys := mocks.NewSystem(t)
	sys.EXPECT().LookPath("claude").Return("/usr/local/bin/claude", nil)
	sys.EXPECT().HomeDir().Return("/Users/me", nil)
	sys.EXPECT().EvalSymlinks("/usr/local/bin/claude").Return("/opt/claude/2.1.332/claude", nil)
	sys.EXPECT().IsExecutable("/opt/claude/2.1.332/claude").Return(true)
	sys.EXPECT().Output(mock.Anything, "/opt/claude/2.1.332/claude", []string{"--version"}).
		Return([]byte(claudeOutput), nil)
	stamped(sys, "/opt/claude/2.1.332/claude")
	return sys
}

// stamped gives the executable at path, and the runner, the stamp they were installed with.
func stamped(sys *mocks.System, path string) {
	sys.EXPECT().Stat(path).Return(stamp, nil).Maybe()
	sys.EXPECT().EvalSymlinks("/opt/hubloo-runner").Return("/opt/hubloo-runner", nil).Maybe()
	sys.EXPECT().Stat("/opt/hubloo-runner").Return(stamp, nil).Maybe()
}

// located is a locator finding the runner /opt/hubloo-runner.
func located(t *testing.T) *runnermocks.Locator {
	t.Helper()
	runners := runnermocks.NewLocator(t)
	runners.EXPECT().Locate(mock.Anything).Return("/opt/hubloo-runner", nil).Maybe()
	return runners
}

func testedWith(t *testing.T, version string) runner.Locator {
	t.Helper()
	runners := located(t)
	runners.EXPECT().Inspect(mock.Anything).
		Return(runner.Info{Path: "/opt/hubloo-runner", Version: "0.4.0", ClaudeCodeVersion: version}, nil)
	return runners
}

func TestCheckClassifiesTheVersionOfClaude(t *testing.T) {
	for tested, want := range map[string]struct {
		minimum string
		status  compat.Status
	}{
		"2.1.332": {"2.1.0", compat.StatusOK},
		"2.1.400": {"2.1.0", compat.StatusOK},
		"2.1.300": {"2.1.0", compat.StatusNewer},
		"2.0.900": {"2.0.0", compat.StatusNewer},
		"2.2.0":   {"2.2.0", compat.StatusTooOld},
		"3":       {"3.0.0", compat.StatusTooOld},
	} {
		t.Run(tested, func(t *testing.T) {
			checker := compat.NewChecker(machine(t, "2.1.332 (Claude Code)\n"), testedWith(t, tested))

			got, err := checker.Check(t.Context())

			require.NoError(t, err)
			assert.Equal(t, compat.Report{
				ClaudePath:     "/opt/claude/2.1.332/claude",
				ClaudeVersion:  "2.1.332",
				TestedVersion:  tested,
				MinimumVersion: want.minimum,
				Status:         want.status,
			}, got)
		})
	}
}

func TestMinimumVersionIsTheFirstPatchOfTheTestedMinor(t *testing.T) {
	for tested, want := range map[string]string{"2.1.332": "2.1.0", "2.1": "2.1.0", "3": "3.0.0", "v1.4.2-beta": "1.4.0"} {
		got, err := compat.MinimumVersion(tested)

		require.NoError(t, err)
		assert.Equal(t, want, got, tested)
	}
	_, err := compat.MinimumVersion("unknown")
	require.ErrorIs(t, err, compat.ErrVersionUnreadable)
}

func TestCheckLooksInTheCommonLocationsWhenPathHasNoClaude(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().LookPath("claude").Return("", errMissing)
	sys.EXPECT().HomeDir().Return("/Users/me", nil)
	sys.EXPECT().EvalSymlinks("/Users/me/.local/bin/claude").Return("", errMissing)
	sys.EXPECT().EvalSymlinks("/Users/me/.claude/local/claude").Return("/Users/me/.claude/local/claude", nil)
	sys.EXPECT().IsExecutable("/Users/me/.claude/local/claude").Return(true)
	sys.EXPECT().Output(mock.Anything, "/Users/me/.claude/local/claude", []string{"--version"}).
		Return([]byte("2.1.332 (Claude Code)"), nil)
	stamped(sys, "/Users/me/.claude/local/claude")

	got, err := compat.NewChecker(sys, testedWith(t, "2.1.332")).Check(t.Context())

	require.NoError(t, err)
	assert.Equal(t, "/Users/me/.claude/local/claude", got.ClaudePath)
	assert.Equal(t, compat.StatusOK, got.Status)
}

func TestCheckReportsAMachineWithoutClaude(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().LookPath("claude").Return("", errMissing)
	sys.EXPECT().HomeDir().Return("", errMissing)
	sys.EXPECT().EvalSymlinks("/opt/homebrew/bin/claude").Return("/opt/homebrew/bin/claude", nil)
	sys.EXPECT().IsExecutable("/opt/homebrew/bin/claude").Return(false)
	sys.EXPECT().EvalSymlinks("/usr/local/bin/claude").Return("", errMissing)

	got, err := compat.NewChecker(sys, runnermocks.NewLocator(t)).Check(t.Context())

	require.NoError(t, err)
	assert.Equal(t, compat.StatusNotFound, got.Status)
	assert.True(t, got.Blocking())
	require.ErrorIs(t, got.Err(), compat.ErrClaudeNotFound)
	assert.Equal(t, "CLAUDE_NOT_FOUND", got.Err().Error())
}

func TestCheckFailsWhenClaudeHasNoReadableVersion(t *testing.T) {
	for name, output := range map[string]struct {
		out []byte
		err error
	}{
		"failing": {err: errMissing},
		"garbled": {out: []byte("Claude Code\n")},
	} {
		t.Run(name, func(t *testing.T) {
			sys := mocks.NewSystem(t)
			sys.EXPECT().LookPath("claude").Return("/bin/claude", nil)
			sys.EXPECT().HomeDir().Return("/Users/me", nil)
			sys.EXPECT().EvalSymlinks("/bin/claude").Return("/bin/claude", nil)
			sys.EXPECT().IsExecutable("/bin/claude").Return(true)
			sys.EXPECT().Output(mock.Anything, "/bin/claude", []string{"--version"}).Return(output.out, output.err)
			stamped(sys, "/bin/claude")

			got, err := compat.NewChecker(sys, located(t)).Check(t.Context())

			require.ErrorIs(t, err, compat.ErrVersionUnreadable)
			assert.Equal(t, "/bin/claude", got.ClaudePath)
		})
	}
}

func TestCheckFailsWithoutARunner(t *testing.T) {
	runners := runnermocks.NewLocator(t)
	runners.EXPECT().Locate(mock.Anything).Return("", runner.ErrNotFound)
	runners.EXPECT().Inspect(mock.Anything).Return(runner.Info{}, runner.ErrNotFound)

	got, err := compat.NewChecker(machine(t, "2.1.332 (Claude Code)"), runners).Check(t.Context())

	require.ErrorIs(t, err, runner.ErrNotFound)
	assert.Equal(t, "2.1.332", got.ClaudeVersion)
}

func TestCheckFailsWhenTheTestedVersionIsUnknown(t *testing.T) {
	_, err := compat.NewChecker(machine(t, "2.1.332 (Claude Code)"), testedWith(t, "unknown")).Check(t.Context())

	require.ErrorIs(t, err, compat.ErrVersionUnreadable)
}

func TestCheckRemembersItsReportWhileNeitherExecutableChanges(t *testing.T) {
	for name, changed := range map[string]func(sys *mocks.System){
		"claude updated in place": func(sys *mocks.System) {
			sys.EXPECT().Stat("/opt/claude/2.1.332/claude").Unset()
			sys.EXPECT().Stat("/opt/claude/2.1.332/claude").Return(system.Stamp{Size: stamp.Size + 1, ModTime: stamp.ModTime}, nil)
		},
		"runner replaced": func(sys *mocks.System) {
			sys.EXPECT().Stat("/opt/hubloo-runner").Unset()
			sys.EXPECT().Stat("/opt/hubloo-runner").Return(system.Stamp{Size: stamp.Size, ModTime: stamp.ModTime.Add(time.Second)}, nil)
		},
	} {
		t.Run(name, func(t *testing.T) {
			sys := machine(t, "2.1.332 (Claude Code)")
			runners := testedWith(t, "2.1.332")
			checker := compat.NewChecker(sys, runners)

			first, err := checker.Check(t.Context())
			require.NoError(t, err)
			again, err := checker.Check(t.Context())
			require.NoError(t, err)
			assert.Equal(t, first, again)
			sys.AssertNumberOfCalls(t, "Output", 1)
			runners.(*runnermocks.Locator).AssertNumberOfCalls(t, "Inspect", 1)

			changed(sys)
			_, err = checker.Check(t.Context())
			require.NoError(t, err)

			sys.AssertNumberOfCalls(t, "Output", 2)
			runners.(*runnermocks.Locator).AssertNumberOfCalls(t, "Inspect", 2)
		})
	}
}

func TestCheckRunsAgainWhenAnExecutableCannotBeStamped(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().LookPath("claude").Return("/bin/claude", nil)
	sys.EXPECT().HomeDir().Return("/Users/me", nil)
	sys.EXPECT().EvalSymlinks("/bin/claude").Return("/bin/claude", nil)
	sys.EXPECT().IsExecutable("/bin/claude").Return(true)
	sys.EXPECT().Output(mock.Anything, "/bin/claude", []string{"--version"}).Return([]byte("2.1.332"), nil)
	sys.EXPECT().Stat("/bin/claude").Return(stamp, nil)
	sys.EXPECT().EvalSymlinks("/opt/hubloo-runner").Return("", errMissing).Once()
	sys.EXPECT().EvalSymlinks("/opt/hubloo-runner").Return("/opt/hubloo-runner", nil)
	sys.EXPECT().Stat("/opt/hubloo-runner").Return(system.Stamp{}, errMissing)
	runners := testedWith(t, "2.1.332")
	checker := compat.NewChecker(sys, runners)

	for range 2 {
		_, err := checker.Check(t.Context())
		require.NoError(t, err)
	}

	sys.AssertNumberOfCalls(t, "Output", 2)
}

func TestCheckForgetsNothingOnAFailedCheck(t *testing.T) {
	runners := located(t)
	runners.EXPECT().Inspect(mock.Anything).Return(runner.Info{}, runner.ErrVersionUnreadable).Once()
	runners.EXPECT().Inspect(mock.Anything).Return(runner.Info{ClaudeCodeVersion: "2.1.332"}, nil)
	checker := compat.NewChecker(machine(t, "2.1.332"), runners)

	_, err := checker.Check(t.Context())
	require.ErrorIs(t, err, runner.ErrVersionUnreadable)
	got, err := checker.Check(t.Context())

	require.NoError(t, err)
	assert.Equal(t, compat.StatusOK, got.Status)
}

func TestConcurrentChecksAgree(t *testing.T) {
	checker := compat.NewChecker(machine(t, "2.1.332"), testedWith(t, "2.1.332"))

	reports := make([]compat.Report, 8)
	errs := make([]error, 8)
	var checking sync.WaitGroup
	for i := range 8 {
		checking.Go(func() { reports[i], errs[i] = checker.Check(t.Context()) })
	}
	checking.Wait()

	for i := range 8 {
		require.NoError(t, errs[i])
		assert.Equal(t, compat.StatusOK, reports[i].Status)
	}
}

func TestReportBlocksOnlyOnATooOldOrMissingClaude(t *testing.T) {
	tooOld := compat.Report{ClaudeVersion: "2.0.0", TestedVersion: "2.1.3", MinimumVersion: "2.1.0", Status: compat.StatusTooOld}

	assert.True(t, tooOld.Blocking())
	require.ErrorIs(t, tooOld.Err(), compat.ErrClaudeTooOld)
	assert.Contains(t, tooOld.Err().Error(), "2.0.0 is older than 2.1.0")
	for _, status := range []compat.Status{compat.StatusOK, compat.StatusNewer} {
		assert.False(t, compat.Report{Status: status}.Blocking())
		assert.NoError(t, compat.Report{Status: status}.Err())
	}
}

func TestCompareVersions(t *testing.T) {
	for _, tc := range []struct {
		a, b string
		want int
	}{
		{"2.1.332", "2.1.332", 0},
		{"2.1.332", "2.1.40", 1},
		{"2.1.9", "2.1.10", -1},
		{"2.1", "2.1.0", 0},
		{"2.1", "2.1.1", -1},
		{"3", "2.99.99", 1},
		{"v2.1.0", "2.1.0", 0},
		{"2.1.0-beta.1", "2.1.0", 0},
		{"2.1.332 (Claude Code)", "2.1.332", 0},
	} {
		got, err := compat.CompareVersions(tc.a, tc.b)
		require.NoError(t, err, tc.a+" vs "+tc.b)
		assert.Equal(t, tc.want, got, tc.a+" vs "+tc.b)
	}
}

func TestCompareVersionsRefusesWhatIsNoVersion(t *testing.T) {
	for _, tc := range [][2]string{{"unknown", "2.1.0"}, {"2.1.0", "dev"}, {"99999999999999999999", "1"}} {
		_, err := compat.CompareVersions(tc[0], tc[1])

		require.ErrorIs(t, err, compat.ErrVersionUnreadable, tc)
	}
}

func TestCheckFindsClaudeInThePathOfTheAgents(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().LookPath("claude").Return("", errMissing)
	sys.EXPECT().HomeDir().Return("/Users/me", nil)
	sys.EXPECT().EvalSymlinks("/Users/me/.local/share/mise/shims/claude").Return("", errMissing)
	nvm := "/Users/me/.nvm/versions/node/v22.0.0/bin/claude"
	sys.EXPECT().EvalSymlinks(nvm).Return(nvm, nil)
	sys.EXPECT().IsExecutable(nvm).Return(true)
	sys.EXPECT().Output(mock.Anything, nvm, []string{"--version"}).Return([]byte("2.1.332 (Claude Code)\n"), nil)
	stamped(sys, nvm)
	env := envmocks.NewEnvironment(t)
	env.EXPECT().Environ(mock.Anything).Return([]string{
		"HOME=/Users/me", "PATH=/Users/me/.local/share/mise/shims::relative:/Users/me/.nvm/versions/node/v22.0.0/bin:/usr/bin",
	})

	got, err := compat.NewCheckerWithEnvironment(sys, testedWith(t, "2.1.332"), env).Check(t.Context())

	require.NoError(t, err)
	assert.Equal(t, nvm, got.ClaudePath)
	assert.Equal(t, compat.StatusOK, got.Status)
}

func TestCheckPrefersTheClaudeOfThePathOfTheService(t *testing.T) {
	env := envmocks.NewEnvironment(t)
	env.EXPECT().Environ(mock.Anything).Return([]string{"PATH=/Users/me/.nvm/versions/node/v22.0.0/bin"})

	got, err := compat.NewCheckerWithEnvironment(machine(t, "2.1.332 (Claude Code)\n"), testedWith(t, "2.1.332"), env).
		Check(t.Context())

	require.NoError(t, err)
	assert.Equal(t, "/opt/claude/2.1.332/claude", got.ClaudePath)
}
