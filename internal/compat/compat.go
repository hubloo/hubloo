// Package compat finds the claude executable of the machine and tells whether the runner can drive
// it: a claude older than the minimum the runner supports is refused, a newer one than the runner
// was tested with is allowed.
package compat

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/runner"
	"github.com/hubloo/hubloo/internal/userenv"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// Module provides the Checker of the service, which looks for claude in the PATH of the agents too.
var Module = fx.Module("compat", fx.Provide(NewCheckerWithEnvironment))

var (
	// ErrClaudeNotFound is returned when no claude executable can be found.
	ErrClaudeNotFound = errors.New("CLAUDE_NOT_FOUND")
	// ErrClaudeTooOld is returned when claude is older than the minimum version the runner supports.
	ErrClaudeTooOld = errors.New("CLAUDE_TOO_OLD")
	// ErrVersionUnreadable is returned when a version cannot be read or parsed.
	ErrVersionUnreadable = errors.New("VERSION_UNREADABLE")
)

// Status is how the claude of the machine compares to the versions the runner supports.
type Status string

const (
	// StatusOK is a claude between the minimum and the tested version.
	StatusOK Status = "OK"
	// StatusNewer is a claude newer than the tested version: allowed, with a warning.
	StatusNewer Status = "NEWER"
	// StatusTooOld is a claude older than the minimum version: sessions cannot start.
	StatusTooOld Status = "TOO_OLD"
	// StatusNotFound is a machine without claude: sessions cannot start.
	StatusNotFound Status = "NOT_FOUND"
)

// Report is the result of a check.
type Report struct {
	// ClaudePath is the claude executable, its links resolved; empty when it is not found.
	ClaudePath string
	// ClaudeVersion is the version of claude, such as 2.1.332.
	ClaudeVersion string
	// TestedVersion is the version of Claude Code the runner was tested with.
	TestedVersion string
	// MinimumVersion is the oldest version of Claude Code the runner supports.
	MinimumVersion string
	// Status classifies ClaudeVersion against MinimumVersion and TestedVersion.
	Status Status
}

// Blocking tells whether sessions cannot start with this claude.
func (r Report) Blocking() bool {
	return r.Status == StatusNotFound || r.Status == StatusTooOld
}

// Err returns the error of a blocking status, or nil.
func (r Report) Err() error {
	switch r.Status {
	case StatusNotFound:
		return ErrClaudeNotFound
	case StatusTooOld:
		return fmt.Errorf("claude %s is older than %s: %w", r.ClaudeVersion, r.MinimumVersion, ErrClaudeTooOld)
	case StatusOK, StatusNewer:
	}
	return nil
}

// Checker checks the claude of the machine against the runner.
type Checker interface {
	// Check finds claude and classifies its version. A machine without claude is a report with
	// StatusNotFound, not an error; an error means the versions could not be compared, and the
	// report holds what was found until then.
	Check(ctx context.Context) (Report, error)
}

// commonLocations are where the installers of Claude Code put claude, for a PATH that misses them
// such as the one of a service started by launchd. The first ones are under the home directory.
var commonLocations = []string{
	".local/bin/claude",
	".claude/local/claude",
	"/opt/homebrew/bin/claude",
	"/usr/local/bin/claude",
}

// versionNumber is the dotted number a version line starts with, such as 2.1.332 in
// "2.1.332 (Claude Code)".
var versionNumber = regexp.MustCompile(`^\s*v?(\d+(?:\.\d+)*)`)

// leadingNumber returns the dotted number version starts with, or "".
func leadingNumber(version string) string {
	if match := versionNumber.FindStringSubmatch(version); match != nil {
		return match[1]
	}
	return ""
}

type executableChecker struct {
	sys     system.System
	runners runner.Locator
	// env is the environment of the agents, in whose PATH claude is looked for after the one of
	// the process; nil, it is not.
	env userenv.Environment

	// mu guards last.
	mu sync.Mutex
	// last is the report of the last check that succeeded, with the executables it read.
	last *checked
}

// checked is a report and the executables it was read from: the same files, unchanged, give the
// same report.
type checked struct {
	binaries binaries
	report   Report
}

// binaries names the claude and the runner a check reads, each by its path, links resolved, and
// its stamp.
type binaries struct {
	claude, runner           string
	claudeStamp, runnerStamp system.Stamp
}

// NewChecker returns the Checker looking for claude on the given system and comparing it to the
// runner the locator finds. It remembers its last report for as long as neither executable changes:
// running both to read their versions takes a fifth of a second, which every start of an agent and
// every menu would otherwise pay.
func NewChecker(sys system.System, runners runner.Locator) Checker {
	return &executableChecker{sys: sys, runners: runners}
}

// NewCheckerWithEnvironment is NewChecker looking for claude in the PATH of env too, after the
// one of the process: launchd gives the service the folders of the system alone, where a claude
// installed through nvm or mise is missing.
func NewCheckerWithEnvironment(sys system.System, runners runner.Locator, env userenv.Environment) Checker {
	return &executableChecker{sys: sys, runners: runners, env: env}
}

func (c *executableChecker) Check(ctx context.Context) (Report, error) {
	path, found := c.findClaude(ctx)
	if !found {
		return Report{Status: StatusNotFound}, nil
	}
	current, known := c.binaries(ctx, path)
	if known {
		if report, ok := c.remembered(current); ok {
			return report, nil
		}
	}
	report, err := c.check(ctx, path)
	if err == nil && known {
		c.mu.Lock()
		c.last = &checked{binaries: current, report: report}
		c.mu.Unlock()
	}
	return report, err
}

// remembered returns the last report when it was read from the same executables.
func (c *executableChecker) remembered(current binaries) (Report, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.last == nil || c.last.binaries != current {
		return Report{}, false
	}
	return c.last.report, true
}

// binaries names the executables a check of the claude at path reads, and false when one cannot be
// told, which leaves the check to run.
func (c *executableChecker) binaries(ctx context.Context, claude string) (binaries, bool) {
	claudeStamp, err := c.sys.Stat(claude)
	if err != nil {
		return binaries{}, false
	}
	located, err := c.runners.Locate(ctx)
	if err != nil {
		return binaries{}, false
	}
	runnerPath, err := c.sys.EvalSymlinks(located)
	if err != nil {
		return binaries{}, false
	}
	runnerStamp, err := c.sys.Stat(runnerPath)
	if err != nil {
		return binaries{}, false
	}
	return binaries{claude: claude, runner: runnerPath, claudeStamp: claudeStamp, runnerStamp: runnerStamp}, true
}

// check reads the versions of the claude at path and of the runner, and classifies them.
func (c *executableChecker) check(ctx context.Context, path string) (Report, error) {
	report := Report{ClaudePath: path}
	out, err := c.sys.Output(ctx, path, "--version")
	if err != nil {
		return report, fmt.Errorf("read the version of claude: %w: %w", ErrVersionUnreadable, err)
	}
	report.ClaudeVersion = leadingNumber(string(out))
	if report.ClaudeVersion == "" {
		return report, fmt.Errorf("parse the version claude printed: %w", ErrVersionUnreadable)
	}
	info, err := c.runners.Inspect(ctx)
	if err != nil {
		return report, fmt.Errorf("read the version the runner was tested with: %w", err)
	}
	report.TestedVersion = info.ClaudeCodeVersion
	if report.MinimumVersion, err = MinimumVersion(report.TestedVersion); err != nil {
		return report, err
	}
	belowMinimum, err := CompareVersions(report.ClaudeVersion, report.MinimumVersion)
	if err != nil {
		return report, err
	}
	aboveTested, err := CompareVersions(report.ClaudeVersion, report.TestedVersion)
	if err != nil {
		return report, err
	}
	switch {
	case belowMinimum < 0:
		report.Status = StatusTooOld
	case aboveTested > 0:
		report.Status = StatusNewer
	default:
		report.Status = StatusOK
	}
	return report, nil
}

// MinimumVersion is the oldest claude a runner tested with the given version supports: the same
// major and minor, patch 0. The patches of a minor version are expected to keep the protocol of
// the SDK, so an older patch than the tested one is no reason to block.
func MinimumVersion(tested string) (string, error) {
	parts, err := parseVersion(tested)
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("%d.%d.0", parts[0], part(parts, 1)), nil
}

// findClaude returns the first claude of the PATH of the process, then of the PATH of the agents,
// then of the common locations, its links resolved. The PATH of the process comes first, so that
// a service run with a claude of its own runs that one.
func (c *executableChecker) findClaude(ctx context.Context) (string, bool) {
	candidates := make([]string, 0, 1+len(commonLocations))
	if path, err := c.sys.LookPath("claude"); err == nil {
		candidates = append(candidates, path)
	}
	candidates = append(candidates, c.inAgentPath(ctx)...)
	home, homeErr := c.sys.HomeDir()
	for _, location := range commonLocations {
		if !filepath.IsAbs(location) {
			if homeErr != nil {
				continue
			}
			location = filepath.Join(home, location)
		}
		candidates = append(candidates, location)
	}
	for _, candidate := range candidates {
		resolved, err := c.sys.EvalSymlinks(candidate)
		if err == nil && c.sys.IsExecutable(resolved) {
			return resolved, true
		}
	}
	return "", false
}

// inAgentPath returns where claude would be in each folder of the PATH of the agents.
func (c *executableChecker) inAgentPath(ctx context.Context) []string {
	if c.env == nil {
		return nil
	}
	var candidates []string
	for _, entry := range c.env.Environ(ctx) {
		path, ok := strings.CutPrefix(entry, "PATH=")
		if !ok {
			continue
		}
		for dir := range strings.SplitSeq(path, string(os.PathListSeparator)) {
			if filepath.IsAbs(dir) {
				candidates = append(candidates, filepath.Join(dir, "claude"))
			}
		}
	}
	return candidates
}

// CompareVersions compares two versions on their dotted numbers, a missing number counting as 0:
// -1 when a is older than b, 0 when they are equal, +1 when a is newer. Anything after the
// numbers, such as a pre-release suffix, is ignored.
func CompareVersions(a, b string) (int, error) {
	left, err := parseVersion(a)
	if err != nil {
		return 0, err
	}
	right, err := parseVersion(b)
	if err != nil {
		return 0, err
	}
	for i := range max(len(left), len(right)) {
		l, r := part(left, i), part(right, i)
		if l != r {
			if l < r {
				return -1, nil
			}
			return 1, nil
		}
	}
	return 0, nil
}

func parseVersion(version string) ([]int, error) {
	number := leadingNumber(version)
	if number == "" {
		return nil, fmt.Errorf("parse the version %q: %w", version, ErrVersionUnreadable)
	}
	fields := strings.Split(number, ".")
	parts := make([]int, len(fields))
	for i, field := range fields {
		n, err := strconv.Atoi(field)
		if err != nil {
			return nil, fmt.Errorf("parse the version %q: %w: %w", version, ErrVersionUnreadable, err)
		}
		parts[i] = n
	}
	return parts, nil
}

func part(parts []int, i int) int {
	if i < len(parts) {
		return parts[i]
	}
	return 0
}
