package userenv_test

import (
	"bytes"
	"cmp"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/userenv"
)

// syncBuffer collects the logs written by the goroutine that resolves.
type syncBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *syncBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *syncBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

// fakeShells is the folder of the fake login shells: zsh, and tcsh, a hard link to it. One script
// serves every test: macOS assesses a new executable the first time it runs, which takes a second.
var fakeShells string

func TestMain(m *testing.M) {
	os.Exit(withFakeShells(m))
}

func withFakeShells(m *testing.M) int {
	dir, err := os.MkdirTemp("", "fakeshell")
	if err != nil {
		_, _ = fmt.Fprintln(os.Stderr, err)
		return 1
	}
	defer func() { _ = os.RemoveAll(dir) }()
	// FAKE_RC runs as the startup files of the shell would, FAKE_LOGOUT as its logout file.
	// A csh, given -l alone, reads its command on stdin.
	script := "#!/bin/sh\neval \"$FAKE_RC\"\nfor last; do :; done\nif [ \"$last\" = -l ]; then last=$(cat); fi\n" +
		"/bin/sh -c \"$last\"\neval \"$FAKE_LOGOUT\"\n"
	zsh := filepath.Join(dir, "zsh")
	if err := os.WriteFile(zsh, []byte(script), 0o700); err != nil { //nolint:gosec // the fake shell
		_, _ = fmt.Fprintln(os.Stderr, err)
		return 1
	}
	if err := os.Link(zsh, filepath.Join(dir, "tcsh")); err != nil {
		_, _ = fmt.Fprintln(os.Stderr, err)
		return 1
	}
	if err := exec.CommandContext(context.Background(), zsh, "-c", "true").Run(); err != nil {
		_, _ = fmt.Fprintln(os.Stderr, "run the fake shell:", err)
		return 1
	}
	fakeShells = dir
	return m.Run()
}

// service is the environment of a service under launchd.
func service(t *testing.T) []string {
	t.Helper()
	return []string{
		"HOME=" + t.TempDir(), "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "SHELL=/bin/zsh", "USER=someone",
		"XPC_SERVICE_NAME=com.hubloo.service", "XPC_FLAGS=0x0", "OSLogRateLimit=64",
	}
}

// login is the login shell of a test: the fake shell named name, zsh when empty, whose startup
// files run rc and whose logout file runs logout; none when shell is "none".
type login struct {
	name, rc, logout string
	// home is the home directory of the user; a new folder when empty.
	home string
}

type fixture struct {
	env  userenv.Environment
	lc   *fxtest.Lifecycle
	logs *syncBuffer
	home string
}

// start starts an Environment of the login shell, never looking in a folder of the machine for
// tools.
func start(t *testing.T, shell login, opts userenv.Options) fixture {
	t.Helper()
	f := fixture{lc: fxtest.NewLifecycle(t), logs: &syncBuffer{}, home: shell.home}
	if f.home == "" {
		f.home = t.TempDir()
	}
	if opts.Service == nil {
		opts.Service = service(t)
	}
	opts.Service = append(opts.Service, "FAKE_RC="+shell.rc, "FAKE_LOGOUT="+shell.logout)
	if opts.ToolDirs == nil {
		opts.ToolDirs = []string{}
	}
	cfg := config.Config{UserShell: filepath.Join(fakeShells, cmp.Or(shell.name, "zsh")), HomeDir: f.home}
	if shell.name == "none" {
		cfg.UserShell = ""
	}
	f.env = userenv.NewEnvironmentWithOptions(f.lc, cfg, zerolog.New(f.logs), opts)
	f.lc.RequireStart()
	t.Cleanup(func() { f.lc.RequireStop() })
	return f
}

// lookup returns the value of key in env, and whether it is there.
func lookup(env []string, key string) (string, bool) {
	for _, entry := range env {
		if k, v, ok := strings.Cut(entry, "="); ok && k == key {
			return v, true
		}
	}
	return "", false
}

func value(t *testing.T, env []string, key string) string {
	t.Helper()
	v, ok := lookup(env, key)
	require.True(t, ok, "%s is in the environment", key)
	return v
}

func TestTheEnvironmentIsTheOneOfTheLoginShellWhateverItsFilesPrint(t *testing.T) {
	args := filepath.Join(t.TempDir(), "args")
	shell := login{rc: `
echo "$@" > ` + args + `
echo "Welcome back. Last login: today"
printf 'a partial line with = and a NUL\000'
echo "a warning" >&2
export PATH="/opt/homebrew/bin:$HOME/go/bin:$PATH"
export LANG=fr_FR.UTF-8
export MULTILINE="first
second"
export EMPTY=
export WITH_EQUALS="a=b=c"
pwd > ` + args + `.pwd
`, logout: `echo "Bye from the logout file"`}

	f := start(t, shell, userenv.Options{})
	env := f.env.Environ(t.Context())

	assert.Equal(t, "/opt/homebrew/bin:"+value(t, env, "HOME")+"/go/bin:/usr/bin:/bin:/usr/sbin:/sbin", value(t, env, "PATH"))
	assert.Equal(t, "fr_FR.UTF-8", value(t, env, "LANG"))
	assert.Equal(t, "first\nsecond", value(t, env, "MULTILINE"))
	assert.Empty(t, value(t, env, "EMPTY"))
	assert.Equal(t, "a=b=c", value(t, env, "WITH_EQUALS"))
	assert.Equal(t, "someone", value(t, env, "USER"), "the variables of the service stay")
	given, err := os.ReadFile(args)
	require.NoError(t, err)
	assert.Regexp(t, `^-l -i -c `, string(given), "an interactive login shell")
	pwd, err := os.ReadFile(args + ".pwd")
	require.NoError(t, err)
	resolvedHome, err := filepath.EvalSymlinks(f.home)
	require.NoError(t, err)
	assert.Equal(t, resolvedHome, strings.TrimSpace(string(pwd)), "the shell starts in the home directory")
	for _, entry := range env {
		if strings.HasPrefix(entry, "FAKE_") {
			continue
		}
		assert.NotContains(t, entry, "Welcome")
		assert.NotContains(t, entry, "Bye")
		assert.NotContains(t, entry, "hubloo-env-")
	}
	assert.Contains(t, f.logs.String(), `"variables":`)
}

func TestCshAndTcshAreGivenLoginAloneAndTheirCommandOnStdin(t *testing.T) {
	args := filepath.Join(t.TempDir(), "args")
	shell := login{name: "tcsh", rc: `echo "$@" > ` + args + `; export FROM_SHELL=yes`}

	f := start(t, shell, userenv.Options{})
	env := f.env.Environ(t.Context())

	given, err := os.ReadFile(args)
	require.NoError(t, err)
	assert.Equal(t, "-l\n", string(given))
	assert.Equal(t, "yes", value(t, env, "FROM_SHELL"))
}

func TestARealTcshReadsItsCshrcAndItsLogin(t *testing.T) {
	const tcsh = "/bin/tcsh"
	if _, err := os.Stat(tcsh); err != nil {
		t.Skip("no tcsh on this machine")
	}
	home := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(home, ".cshrc"), []byte("setenv FROM_CSHRC yes\n"), 0o600))
	require.NoError(t, os.WriteFile(filepath.Join(home, ".login"), []byte("echo welcome\nsetenv FROM_LOGIN yes\n"), 0o600))
	lc := fxtest.NewLifecycle(t)
	svc := []string{"HOME=" + home, "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "USER=someone"}
	env := userenv.NewEnvironmentWithOptions(lc, config.Config{UserShell: tcsh, HomeDir: home}, zerolog.Nop(),
		userenv.Options{Service: svc, ToolDirs: []string{}})
	lc.RequireStart()
	t.Cleanup(func() { lc.RequireStop() })

	got := env.Environ(t.Context())

	assert.Equal(t, "yes", value(t, got, "FROM_CSHRC"))
	assert.Equal(t, "yes", value(t, got, "FROM_LOGIN"))
}

func TestTheShellReadsNothingAndKnowsItResolves(t *testing.T) {
	// cat reads stdin to its end: a shell given a terminal or a pipe nobody closes would hang.
	shell := login{rc: `cat; export SAW="$HUBLOO_RESOLVING_ENVIRONMENT"`}

	f := start(t, shell, userenv.Options{Timeout: time.Minute})
	env := f.env.Environ(t.Context())

	assert.Equal(t, "1", value(t, env, "SAW"))
	_, kept := lookup(env, userenv.ResolvingVariable)
	assert.False(t, kept, "the agents never see the variable of the resolution")
}

func TestTheShellHasNoSayOverTheVariablesOfLaunchdTheServiceAndClaudeCode(t *testing.T) {
	shell := login{rc: `
export XPC_SERVICE_NAME=0 LaunchInstanceID=abc __CFBundleIdentifier=com.apple.Terminal
export HUBLOO_DATA_DIR=/elsewhere CLAUDE_CONFIG_DIR=/shell/claude CLAUDE_CODE_USE_BEDROCK=1
export ANTHROPIC_API_KEY=from-the-shell ANTHROPIC_MODEL=haiku
export SSH_AUTH_SOCK=/agent/of/the/shell AWS_PROFILE=work NODE_OPTIONS=--max-old-space-size=4096
cd /`}
	svc := append(service(t), "CLAUDE_CONFIG_DIR=/service/claude", "SSH_AUTH_SOCK=/launchd/agent")

	f := start(t, shell, userenv.Options{Service: svc})
	env := f.env.Environ(t.Context())

	for _, key := range []string{
		"XPC_SERVICE_NAME", "XPC_FLAGS", "OSLogRateLimit", "LaunchInstanceID", "__CFBundleIdentifier",
		"HUBLOO_DATA_DIR", "CLAUDE_CODE_USE_BEDROCK", "ANTHROPIC_API_KEY", "ANTHROPIC_MODEL",
		"PWD", "OLDPWD", "SHLVL", "_",
	} {
		_, ok := lookup(env, key)
		assert.False(t, ok, "%s is left out", key)
	}
	assert.Equal(t, "/service/claude", value(t, env, "CLAUDE_CONFIG_DIR"), "the value of the service stays")
	assert.Equal(t, "/agent/of/the/shell", value(t, env, "SSH_AUTH_SOCK"), "the shell wins elsewhere")
	assert.Equal(t, "work", value(t, env, "AWS_PROFILE"))
	assert.Equal(t, "--max-old-space-size=4096", value(t, env, "NODE_OPTIONS"))
}

func TestAShellThatHangsFallsBackOnceItsTimeoutPassesAndIsKilledWithItsChildren(t *testing.T) {
	pids := filepath.Join(t.TempDir(), "pids")
	tools, home := t.TempDir(), t.TempDir()
	require.NoError(t, os.MkdirAll(filepath.Join(home, ".local", "bin"), 0o700))
	shell := login{rc: `sleep 60 & echo $$ $! > ` + pids + `; wait`, home: home}

	began := time.Now()
	f := start(t, shell, userenv.Options{
		Timeout:  1500 * time.Millisecond,
		ToolDirs: []string{tools, "/no/such/folder", "~/.local/bin", "~/missing"},
	})
	env := f.env.Environ(t.Context())

	assert.Less(t, time.Since(began), 5*time.Second)
	assert.Equal(t, tools+":"+filepath.Join(f.home, ".local", "bin")+":/usr/bin:/bin:/usr/sbin:/sbin", value(t, env, "PATH"),
		"the folders of tools that exist come first")
	assert.Equal(t, "someone", value(t, env, "USER"))
	_, ok := lookup(env, "XPC_SERVICE_NAME")
	assert.False(t, ok, "the variables of launchd are left out of the fallback too")
	assert.Contains(t, f.logs.String(), "LOGIN_SHELL_TIMEOUT")
	written, err := os.ReadFile(pids)
	require.NoError(t, err)
	for field := range strings.FieldsSeq(string(written)) {
		pid, err := strconv.Atoi(field)
		require.NoError(t, err)
		assert.Eventually(t, func() bool { return syscall.Kill(pid, 0) != nil }, 5*time.Second, 10*time.Millisecond,
			"process %d is killed", pid)
	}
}

func TestAShellThatPrintsNoEnvironmentFallsBack(t *testing.T) {
	shell := login{rc: `echo "zsh: command not found: nvm"; exit 1`}

	f := start(t, shell, userenv.Options{})
	env := f.env.Environ(t.Context())

	assert.Equal(t, "/usr/bin:/bin:/usr/sbin:/sbin", value(t, env, "PATH"))
	assert.Contains(t, f.logs.String(), "LOGIN_SHELL_NO_ENVIRONMENT")
}

func TestAShellThatFailsAfterPrintingItsEnvironmentIsTaken(t *testing.T) {
	shell := login{rc: `export FROM_SHELL=yes`, logout: `exit 3`}

	f := start(t, shell, userenv.Options{})

	assert.Equal(t, "yes", value(t, f.env.Environ(t.Context()), "FROM_SHELL"))
}

func TestWithoutALoginShellTheAgentsRunWithTheEnvironmentOfTheService(t *testing.T) {
	tools := t.TempDir()

	f := start(t, login{name: "none"}, userenv.Options{ToolDirs: []string{tools}})
	env := f.env.Environ(t.Context())

	assert.Equal(t, tools+":/usr/bin:/bin:/usr/sbin:/sbin", value(t, env, "PATH"))
	assert.Contains(t, f.logs.String(), "names no login shell")
}

func TestAnAgentThatCannotWaitTakesTheFallback(t *testing.T) {
	shell := login{rc: `sleep 60`}
	f := start(t, shell, userenv.Options{Timeout: time.Minute})
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	env := f.env.Environ(ctx)

	assert.Equal(t, "/usr/bin:/bin:/usr/sbin:/sbin", value(t, env, "PATH"))
}

func TestStoppingKillsTheShellAndLogsNoFailure(t *testing.T) {
	shell := login{rc: `sleep 60`}
	f := start(t, shell, userenv.Options{Timeout: time.Minute})

	began := time.Now()
	f.lc.RequireStop()

	assert.Less(t, time.Since(began), 5*time.Second)
	assert.NotContains(t, f.logs.String(), "resolve the environment")
	assert.Equal(t, "/usr/bin:/bin:/usr/sbin:/sbin", value(t, f.env.Environ(t.Context()), "PATH"), "a late agent falls back")
}

// countingShell is a shell that exports how many times it ran, and runs as each line of runs
// says, the last one again past them: "ok", "fail" or "slow".
func countingShell(t *testing.T, runs ...string) login {
	t.Helper()
	dir := t.TempDir()
	count := filepath.Join(dir, "count")
	var cases strings.Builder
	for i, run := range runs {
		action := "export RUN=" + strconv.Itoa(i+1)
		switch run {
		case "fail":
			action = "exit 1"
		case "slow":
			action = "sleep 2; " + action
		}
		fmt.Fprintf(&cases, "%d) %s ;;\n", i+1, action)
	}
	cases.WriteString("*) export RUN=$n ;;\n")
	return login{rc: `n=$(( $(cat ` + count + ` 2>/dev/null || echo 0) + 1 )); echo $n > ` + count + `
case $n in
` + cases.String() + `esac`}
}

func TestAnEnvironmentServesUntilItsAgeThenIsResolvedAgain(t *testing.T) {
	young := start(t, countingShell(t, "ok", "ok"), userenv.Options{MaxAge: time.Hour})
	assert.Equal(t, "1", value(t, young.env.Environ(t.Context()), "RUN"))
	assert.Equal(t, "1", value(t, young.env.Environ(t.Context()), "RUN"), "young, it is not resolved again")

	old := start(t, countingShell(t, "ok", "ok"), userenv.Options{MaxAge: time.Nanosecond, StaleWait: time.Minute})
	assert.Equal(t, "1", value(t, old.env.Environ(t.Context()), "RUN"))
	assert.Equal(t, "2", value(t, old.env.Environ(t.Context()), "RUN"), "past its age, the next agent resolves it again")
}

func TestAFailureKeepsTheLastEnvironment(t *testing.T) {
	f := start(t, countingShell(t, "ok", "fail"), userenv.Options{MaxAge: time.Nanosecond, StaleWait: time.Minute})

	assert.Equal(t, "1", value(t, f.env.Environ(t.Context()), "RUN"))
	assert.Equal(t, "1", value(t, f.env.Environ(t.Context()), "RUN"))
	assert.Contains(t, f.logs.String(), "LOGIN_SHELL_NO_ENVIRONMENT")
}

func TestAnAgentWaitsBrieflyForASlowShellThenTakesTheLastEnvironment(t *testing.T) {
	f := start(t, countingShell(t, "ok", "slow"), userenv.Options{MaxAge: time.Nanosecond, StaleWait: 50 * time.Millisecond})
	assert.Equal(t, "1", value(t, f.env.Environ(t.Context()), "RUN"))

	began := time.Now()
	env := f.env.Environ(t.Context())

	assert.Equal(t, "1", value(t, env, "RUN"))
	assert.Less(t, time.Since(began), 2*time.Second, "the agent did not wait for the shell")
	assert.Eventually(t, func() bool {
		v, _ := lookup(f.env.Environ(t.Context()), "RUN")
		return v != "1"
	}, 10*time.Second, 20*time.Millisecond, "the slow resolution lands for the agents after")
}

func TestTheEnvironmentKnownNowNeverWaitsForTheShell(t *testing.T) {
	release := filepath.Join(t.TempDir(), "release")
	shell := countingShell(t, "ok", "slow")
	// Every run waits until the test releases it, as a slow startup file does.
	shell.rc = `while [ ! -f ` + release + ` ]; do sleep 0.05; done; ` + shell.rc
	tools := t.TempDir()
	f := start(t, shell, userenv.Options{
		Timeout: time.Minute, MaxAge: time.Nanosecond, StaleWait: time.Millisecond, ToolDirs: []string{tools},
	})

	began := time.Now()
	resolving := f.env.EnvironNow()

	assert.Less(t, time.Since(began), time.Second)
	assert.Equal(t, tools+":/usr/bin:/bin:/usr/sbin:/sbin", value(t, resolving, "PATH"), "the fallback, while the shell resolves")
	require.NoError(t, os.WriteFile(release, nil, 0o600))
	assert.Equal(t, "1", value(t, f.env.Environ(t.Context()), "RUN"))
	assert.Equal(t, "1", value(t, f.env.EnvironNow(), "RUN"), "the last one, whatever its age")

	assert.Equal(t, "1", value(t, f.env.Environ(t.Context()), "RUN"), "an agent past its age starts the slow shell")
	began = time.Now()
	assert.Equal(t, "1", value(t, f.env.EnvironNow(), "RUN"))
	assert.Less(t, time.Since(began), time.Second, "the shell resolving again is not waited for")
	assert.Eventually(t, func() bool { return value(t, f.env.EnvironNow(), "RUN") == "2" }, 10*time.Second, 20*time.Millisecond)
}

func TestTheLogsHoldNoValue(t *testing.T) {
	shell := login{rc: `export GITHUB_TOKEN=ghp_secretvalue PATH="/secret/path:$PATH"`}

	f := start(t, shell, userenv.Options{})
	f.env.Environ(t.Context())

	assert.NotContains(t, f.logs.String(), "secretvalue")
	assert.NotContains(t, f.logs.String(), "/secret/path")
	assert.NotContains(t, f.logs.String(), "GITHUB_TOKEN")
}

func TestBetweenReadsTheEntriesSeparatedByNULs(t *testing.T) {
	env, ok := userenv.Between([]byte("noise BEGINA=1\x00B=two\nlines\x00not an entry\x00=nokey\x00C=\x00END noise"), "BEGIN", "END")
	require.True(t, ok)
	assert.Equal(t, []string{"A=1", "B=two\nlines", "C="}, env)

	_, ok = userenv.Between([]byte("BEGINA=1\x00"), "BEGIN", "END")
	assert.False(t, ok, "cut short")
	_, ok = userenv.Between([]byte("A=1\x00END"), "BEGIN", "END")
	assert.False(t, ok, "no beginning")
	_, ok = userenv.Between([]byte("BEGINEND"), "BEGIN", "END")
	assert.False(t, ok, "nothing between")
}

func TestMergeOverlaysTheShellOnTheService(t *testing.T) {
	merged := userenv.Merge(
		[]string{"PATH=/usr/bin", "HOME=/h", "XPC_FLAGS=0x0", "CLAUDE_CONFIG_DIR=/c", "malformed"},
		[]string{"PATH=/opt/homebrew/bin:/usr/bin", "LANG=C.UTF-8", "CLAUDE_CONFIG_DIR=/other", "_=/usr/bin/env", "=x"},
	)

	assert.Equal(t, []string{"CLAUDE_CONFIG_DIR=/c", "HOME=/h", "LANG=C.UTF-8", "PATH=/opt/homebrew/bin:/usr/bin"}, merged)
}
