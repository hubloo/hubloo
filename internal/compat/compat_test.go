package compat_test

import (
	"errors"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/runner"
	runnermocks "github.com/hubloo/hubloo/internal/runner/mocks"
	"github.com/hubloo/hubloo/pkg/kit/system/mocks"
)

var errMissing = errors.New("missing")

// machine is a system whose claude, when there is one, is the link /usr/local/bin/claude.
func machine(t *testing.T, claudeOutput string) *mocks.System {
	t.Helper()
	sys := mocks.NewSystem(t)
	sys.EXPECT().LookPath("claude").Return("/usr/local/bin/claude", nil)
	sys.EXPECT().HomeDir().Return("/Users/me", nil)
	sys.EXPECT().EvalSymlinks("/usr/local/bin/claude").Return("/opt/claude/2.1.332/claude", nil)
	sys.EXPECT().IsExecutable("/opt/claude/2.1.332/claude").Return(true)
	sys.EXPECT().Output(mock.Anything, "/opt/claude/2.1.332/claude", []string{"--version"}).
		Return([]byte(claudeOutput), nil)
	return sys
}

func testedWith(t *testing.T, version string) runner.Locator {
	t.Helper()
	runners := runnermocks.NewLocator(t)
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

			got, err := compat.NewChecker(sys, runnermocks.NewLocator(t)).Check(t.Context())

			require.ErrorIs(t, err, compat.ErrVersionUnreadable)
			assert.Equal(t, "/bin/claude", got.ClaudePath)
		})
	}
}

func TestCheckFailsWithoutARunner(t *testing.T) {
	runners := runnermocks.NewLocator(t)
	runners.EXPECT().Inspect(mock.Anything).Return(runner.Info{}, runner.ErrNotFound)

	got, err := compat.NewChecker(machine(t, "2.1.332 (Claude Code)"), runners).Check(t.Context())

	require.ErrorIs(t, err, runner.ErrNotFound)
	assert.Equal(t, "2.1.332", got.ClaudeVersion)
}

func TestCheckFailsWhenTheTestedVersionIsUnknown(t *testing.T) {
	_, err := compat.NewChecker(machine(t, "2.1.332 (Claude Code)"), testedWith(t, "unknown")).Check(t.Context())

	require.ErrorIs(t, err, compat.ErrVersionUnreadable)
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
