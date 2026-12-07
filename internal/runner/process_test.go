package runner_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/config"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	"github.com/hubloo/hubloo/internal/runner"
	"github.com/hubloo/hubloo/pkg/kit/frame"
)

// fakeRunner is the path of the fake runner: a link named hubloo-runner to the test binary.
var fakeRunner string

func TestMain(m *testing.M) {
	if filepath.Base(os.Args[0]) == "hubloo-runner" {
		fakeRunnerMain()
		fakeExit(0)
	}
	os.Exit(linkAndRun(m))
}

func linkAndRun(m *testing.M) int {
	self, err := os.Executable()
	if err != nil {
		fmt.Fprintln(os.Stderr, "find the test binary:", err)
		return 1
	}
	dir, err := os.MkdirTemp("", "fakerunner")
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	defer func() { _ = os.RemoveAll(dir) }()
	fakeRunner = filepath.Join(dir, "hubloo-runner")
	if err := os.Symlink(self, fakeRunner); err != nil {
		fmt.Fprintln(os.Stderr, "link the fake runner:", err)
		return 1
	}
	return m.Run()
}

// path is a Locator always answering the same path.
type path string

func (p path) Locate(context.Context) (string, error) { return string(p), nil }

func (p path) Inspect(context.Context) (runner.Info, error) { return runner.Info{Path: string(p)}, nil }

// environ is an Environment always answering the same variables.
type environ []string

func (e environ) Environ(context.Context) []string { return e }

func (e environ) EnvironNow() []string { return e }

// inherited is the environment of the test, which the fake runner needs to run.
var inherited = environ(os.Environ())

type failingLocator struct{}

func (failingLocator) Locate(context.Context) (string, error) { return "", runner.ErrNotFound }

func (failingLocator) Inspect(context.Context) (runner.Info, error) {
	return runner.Info{}, runner.ErrNotFound
}

// syncBuffer collects the logs written by the goroutines of a process.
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

// launch runs the fake runner with stderr logged only once it exits, as one burst: the entries a
// test sees do not depend on how fast the runner exits.
func launch(t *testing.T, model string, grace time.Duration) (runner.Process, *syncBuffer) {
	t.Helper()
	return launchWith(t, config.Config{}, model, atExit(grace))
}

// atExit is the options that log stderr only once the runner exits.
func atExit(grace time.Duration) runner.Options {
	return runner.Options{Grace: grace, StderrQuiet: time.Hour, StderrMaxDelay: time.Hour}
}

func launchWith(t *testing.T, cfg config.Config, model string, opts runner.Options) (runner.Process, *syncBuffer) {
	t.Helper()
	logs := &syncBuffer{}
	launcher := runner.NewLauncherWithOptions(cfg, path(fakeRunner), inherited, zerolog.New(logs), opts)
	proc, err := launcher.Launch(t.Context(), &runnerv1.Start{Cwd: "/work", Model: model})
	require.NoError(t, err)
	t.Cleanup(func() { _ = proc.Stop(context.Background()) })
	return proc, logs
}

func next(t *testing.T, proc runner.Process) *runnerv1.Event {
	t.Helper()
	select {
	case event, ok := <-proc.Events():
		require.True(t, ok, "the events ended")
		return event
	case <-time.After(10 * time.Second):
		require.FailNow(t, "no event")
		return nil
	}
}

func drain(proc runner.Process) []*runnerv1.Event {
	var events []*runnerv1.Event
	for event := range proc.Events() {
		events = append(events, event)
	}
	return events
}

func send(text string) *runnerv1.Command {
	return &runnerv1.Command{Command: &runnerv1.Command_Send{Send: &runnerv1.Send{Text: text}}}
}

// started reads the Ready of the fake runner and the Start it echoes.
func started(t *testing.T, proc runner.Process) {
	t.Helper()
	assert.Equal(t, "fake", next(t, proc).GetReady().GetRunnerVersion())
	assert.Contains(t, next(t, proc).GetAgentMessage().GetJson(), `"cwd":"/work"`)
}

func TestLaunchGivesStartFirstThenRelaysTheConversation(t *testing.T) {
	proc, _ := launch(t, "", time.Minute)
	started(t, proc)

	require.NoError(t, proc.Send(t.Context(), send("hello")))
	assert.Equal(t, "hello", next(t, proc).GetAgentMessage().GetJson())

	require.NoError(t, proc.Stop(t.Context()))
	events := drain(proc)
	require.Len(t, events, 1)
	assert.Equal(t, "stopped", events[0].GetExited().GetReason())
	require.NoError(t, proc.Wait())
	<-proc.Done()
}

func TestStopKillsARunnerThatDoesNotStopInTime(t *testing.T) {
	proc, logs := launch(t, "stubborn", 100*time.Millisecond)
	started(t, proc)

	require.NoError(t, proc.Stop(t.Context()))

	drain(proc)
	require.ErrorContains(t, proc.Wait(), "killed")
	assert.Contains(t, logs.String(), "did not stop in time")
}

func TestStopKillsTheRunnerOnceItsContextIsDone(t *testing.T) {
	proc, logs := launch(t, "stubborn", time.Minute)
	started(t, proc)
	ctx, cancel := context.WithTimeout(t.Context(), 50*time.Millisecond)
	defer cancel()

	require.NoError(t, proc.Stop(ctx))

	drain(proc)
	require.Error(t, proc.Wait())
	assert.Contains(t, logs.String(), "cancelled")
}

func TestStopKillsTheChildrenOfTheRunner(t *testing.T) {
	proc, _ := launch(t, "stubborn", 100*time.Millisecond)
	started(t, proc)
	require.NoError(t, proc.Send(t.Context(), send("spawn")))
	child, err := strconv.Atoi(next(t, proc).GetAgentMessage().GetJson())
	require.NoError(t, err)

	require.NoError(t, proc.Stop(t.Context()))

	drain(proc)
	assert.Eventually(t, func() bool { return errors.Is(syscall.Kill(child, 0), syscall.ESRCH) },
		5*time.Second, 20*time.Millisecond)
}

func TestACleanStopKillsTheChildrenThatHoldNoPipe(t *testing.T) {
	// The child of the fake runner has /dev/null for stdio: nothing holds the pipes once the
	// runner exits, and the child must go all the same. A few rounds, since the order in which
	// the runner exits and its pipes close varies.
	for range 3 {
		proc, _ := launch(t, "", time.Minute)
		started(t, proc)
		require.NoError(t, proc.Send(t.Context(), send("spawn")))
		child, err := strconv.Atoi(next(t, proc).GetAgentMessage().GetJson())
		require.NoError(t, err)

		require.NoError(t, proc.Stop(t.Context()))

		drain(proc)
		require.NoError(t, proc.Wait())
		assert.Eventually(t, func() bool { return errors.Is(syscall.Kill(child, 0), syscall.ESRCH) },
			5*time.Second, 20*time.Millisecond)
	}
}

// spawnAgent has the fake runner start a fake agent and returns its pid and the one of the command
// it runs in a session of its own.
func spawnAgent(t *testing.T, proc runner.Process) (agent, command int) {
	t.Helper()
	require.NoError(t, proc.Send(t.Context(), send("spawn agent")))
	pids := strings.Fields(next(t, proc).GetAgentMessage().GetJson())
	require.Len(t, pids, 2)
	agent, err := strconv.Atoi(pids[0])
	require.NoError(t, err)
	command, err = strconv.Atoi(pids[1])
	require.NoError(t, err)
	t.Cleanup(func() { _ = syscall.Kill(command, syscall.SIGKILL); _ = syscall.Kill(agent, syscall.SIGKILL) })
	return agent, command
}

// gone tells whether the process pid has ended.
func gone(pid int) func() bool {
	return func() bool { return errors.Is(syscall.Kill(pid, 0), syscall.ESRCH) }
}

func TestAKilledRunnerTakesTheCommandsItsAgentRanInASessionOfTheirOwn(t *testing.T) {
	proc, logs := launch(t, "", time.Minute)
	started(t, proc)
	agent, command := spawnAgent(t, proc)
	// A process the runner did not start, which must outlive it.
	bystander := exec.CommandContext(t.Context(), "sleep", "60")
	bystander.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	require.NoError(t, bystander.Start())
	t.Cleanup(func() { _ = bystander.Process.Kill(); _ = bystander.Wait() })

	require.NoError(t, proc.Send(t.Context(), send("die")))

	drain(proc)
	require.Error(t, proc.Wait())
	assert.Eventually(t, gone(command), 5*time.Second, 20*time.Millisecond)
	assert.Eventually(t, gone(agent), 5*time.Second, 20*time.Millisecond)
	require.NoError(t, syscall.Kill(bystander.Process.Pid, 0), "a process the runner did not start is spared")
	assert.Contains(t, logs.String(), "killed what the runner left running")
}

// recordedAgent launches the fake runner with a quick scan of its processes, has it start a fake
// agent, and waits until the command of the agent is recorded.
func recordedAgent(t *testing.T, model string) (proc runner.Process, agent, command int) {
	t.Helper()
	opts := atExit(time.Minute)
	opts.ScanInterval = 10 * time.Millisecond
	proc, _ = launchWith(t, config.Config{}, model, opts)
	started(t, proc)
	agent, command = spawnAgent(t, proc)
	require.Eventually(t, func() bool { return slices.Contains(runner.Recorded(proc), command) },
		5*time.Second, 10*time.Millisecond)
	return proc, agent, command
}

// killAgent kills the fake agent, which leaves its command to launchd, out of every group of the
// runner.
func killAgent(t *testing.T, agent, command int) {
	t.Helper()
	require.NoError(t, syscall.Kill(agent, syscall.SIGKILL))
	require.Eventually(t, gone(agent), 5*time.Second, 10*time.Millisecond)
	require.NoError(t, syscall.Kill(command, 0))
}

func TestARunnerThatCrashesAfterItsAgentWasKilledTakesTheCommands(t *testing.T) {
	proc, agent, command := recordedAgent(t, "")
	killAgent(t, agent, command)

	require.NoError(t, proc.Send(t.Context(), send("crash")))

	drain(proc)
	require.Error(t, proc.Wait())
	assert.Eventually(t, gone(command), 5*time.Second, 20*time.Millisecond)
}

func TestARunnerThatSaysASignalKilledItsAgentTakesTheCommands(t *testing.T) {
	proc, agent, command := recordedAgent(t, "")
	killAgent(t, agent, command)

	require.NoError(t, proc.Send(t.Context(), send("agent killed")))

	assert.True(t, next(t, proc).GetExited().GetAgentKilled())
	drain(proc)
	require.NoError(t, proc.Wait())
	assert.Eventually(t, gone(command), 5*time.Second, 20*time.Millisecond)
}

func TestACleanStopLeavesTheCommandsOfTheAgentToIt(t *testing.T) {
	proc, agent, command := recordedAgent(t, "")

	require.NoError(t, proc.Stop(t.Context()))

	drain(proc)
	require.NoError(t, proc.Wait())
	assert.Eventually(t, gone(agent), 5*time.Second, 20*time.Millisecond, "the group of the runner goes")
	require.NoError(t, syscall.Kill(command, 0), "a command the agent left is its own business")
}

func TestStopTakesTheCommandsOfTheAgent(t *testing.T) {
	proc, _ := launch(t, "stubborn", 100*time.Millisecond)
	started(t, proc)
	agent, command := spawnAgent(t, proc)

	require.NoError(t, proc.Stop(t.Context()))

	drain(proc)
	assert.Eventually(t, gone(command), 5*time.Second, 20*time.Millisecond)
	assert.Eventually(t, gone(agent), 5*time.Second, 20*time.Millisecond)
}

func TestACrashEndsTheEventsAndRefusesCommands(t *testing.T) {
	proc, _ := launch(t, "", time.Minute)
	started(t, proc)

	require.NoError(t, proc.Send(t.Context(), send("crash")))

	assert.Empty(t, drain(proc))
	require.ErrorContains(t, proc.Wait(), "exit status 3")
	require.ErrorIs(t, proc.Send(t.Context(), send("anyone?")), runner.ErrExited)
	require.NoError(t, proc.Stop(t.Context()))
}

func TestAFrameThatIsNoEventKillsTheRunner(t *testing.T) {
	proc, logs := launch(t, "", time.Minute)
	started(t, proc)

	require.NoError(t, proc.Send(t.Context(), send("garbage")))

	assert.Empty(t, drain(proc))
	require.Error(t, proc.Wait())
	assert.Contains(t, logs.String(), runner.ErrProtocol.Error())
}

// stderrEntry is an entry of the logs that holds stderr.
type stderrEntry struct {
	Level string `json:"level"`
	Lines int    `json:"lines"`
	Bytes int    `json:"bytes"`
}

func stderrEntries(t *testing.T, logs *syncBuffer) []stderrEntry {
	t.Helper()
	var entries []stderrEntry
	for line := range strings.Lines(logs.String()) {
		var entry struct {
			stderrEntry

			Message string `json:"message"`
		}
		require.NoError(t, json.Unmarshal([]byte(line), &entry))
		if entry.Message == "runner stderr" {
			entries = append(entries, entry.stderrEntry)
		}
	}
	return entries
}

// debugIn is the configuration that keeps the text of stderr in the stderr file of dir.
func debugIn(dir string) config.Config {
	return config.Config{DataDir: dir, DebugRunner: true}
}

func readFile(t *testing.T, path string) string {
	t.Helper()
	content, err := os.ReadFile(path)
	require.NoError(t, err)
	return string(content)
}

func TestTheStderrOfTheRunnerIsLoggedByItsSizeAsOneEntry(t *testing.T) {
	proc, logs := launch(t, "", time.Minute)
	started(t, proc)

	require.NoError(t, proc.Send(t.Context(), send("stderr")))
	require.NoError(t, proc.Stop(t.Context()))

	drain(proc)
	require.NoError(t, proc.Wait())
	assert.Equal(t, []stderrEntry{{Level: "debug", Lines: 3, Bytes: 9 + 4096 + 5}}, stderrEntries(t, logs))
	assert.NotContains(t, logs.String(), "a warning")
}

func TestTheTextOfStderrGoesToTheStderrFileWhenAskedNeverToTheLogs(t *testing.T) {
	dir := t.TempDir()
	cfg := debugIn(dir)
	proc, logs := launchWith(t, cfg, "", atExit(time.Minute))
	started(t, proc)

	require.NoError(t, proc.Send(t.Context(), send("stderr")))
	require.NoError(t, proc.Stop(t.Context()))

	drain(proc)
	require.NoError(t, proc.Wait())
	assert.Equal(t, []stderrEntry{{Level: "debug", Lines: 3, Bytes: 9 + 4096 + 5}}, stderrEntries(t, logs))
	assert.NotContains(t, logs.String(), "a warning")
	kept := readFile(t, cfg.RunnerStderrPath())
	assert.Contains(t, kept, "a warning\n"+strings.Repeat("x", 4096)+"\nafter\n")
	assert.Contains(t, kept, "3 lines")
	info, err := os.Stat(cfg.RunnerStderrPath())
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o600), info.Mode().Perm())
}

func TestTheStderrFileIsMadePrivateWhenItExists(t *testing.T) {
	dir := t.TempDir()
	cfg := debugIn(dir)
	require.NoError(t, os.WriteFile(cfg.RunnerStderrPath(), nil, 0o644)) //nolint:gosec // the permissions the test fixes
	proc, _ := launchWith(t, cfg, "", atExit(time.Minute))
	started(t, proc)

	require.NoError(t, proc.Send(t.Context(), send("stderr")))
	require.NoError(t, proc.Stop(t.Context()))

	drain(proc)
	require.NoError(t, proc.Wait())
	info, err := os.Stat(cfg.RunnerStderrPath())
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o600), info.Mode().Perm())
}

func TestTheTextOfStderrStopsAtTheFirstLineOverTheBound(t *testing.T) {
	cfg := debugIn(t.TempDir())
	proc, logs := launchWith(t, cfg, "", atExit(time.Minute))
	started(t, proc)

	require.NoError(t, proc.Send(t.Context(), send("flood")))
	require.NoError(t, proc.Stop(t.Context()))

	drain(proc)
	require.NoError(t, proc.Wait())
	assert.Equal(t, []stderrEntry{{Level: "debug", Lines: 3, Bytes: 4096 + 4096 + 5}}, stderrEntries(t, logs))
	kept := readFile(t, cfg.RunnerStderrPath())
	assert.Contains(t, kept, strings.Repeat("x", 4096)+"\n--- 2 lines dropped\n")
}

func TestTheStderrFileIsMovedAsidePastItsBound(t *testing.T) {
	cfg := debugIn(t.TempDir())
	opts := runner.Options{Grace: time.Minute, StderrFileMax: 100}
	proc, logs := launchWith(t, cfg, "", opts)
	started(t, proc)

	require.NoError(t, proc.Send(t.Context(), send("stderr")))
	require.Eventually(t, func() bool { return len(stderrEntries(t, logs)) == 1 }, 5*time.Second, 10*time.Millisecond)
	require.NoError(t, proc.Send(t.Context(), send("stderr")))
	require.NoError(t, proc.Stop(t.Context()))

	drain(proc)
	require.NoError(t, proc.Wait())
	assert.Contains(t, readFile(t, cfg.RunnerStderrPath()+".1"), "a warning")
	assert.Contains(t, readFile(t, cfg.RunnerStderrPath()), "a warning")
}

func TestAStderrFileThatCannotBeWrittenIsAWarning(t *testing.T) {
	cfg := debugIn(filepath.Join(t.TempDir(), "missing"))
	proc, logs := launchWith(t, cfg, "", atExit(time.Minute))
	started(t, proc)

	require.NoError(t, proc.Send(t.Context(), send("stderr")))
	require.NoError(t, proc.Stop(t.Context()))

	drain(proc)
	require.NoError(t, proc.Wait())
	assert.Contains(t, logs.String(), "keep the stderr of the runner")
	assert.NotContains(t, logs.String(), "a warning")
}

func TestBurstsOfStderrAreLoggedApart(t *testing.T) {
	proc, logs := launchWith(t, config.Config{}, "", runner.Options{Grace: time.Minute})
	started(t, proc)

	require.NoError(t, proc.Send(t.Context(), send("stderr")))
	require.Eventually(t, func() bool { return len(stderrEntries(t, logs)) == 1 }, 5*time.Second, 10*time.Millisecond)
	require.NoError(t, proc.Send(t.Context(), send("stderr")))
	require.NoError(t, proc.Stop(t.Context()))

	drain(proc)
	require.NoError(t, proc.Wait())
	assert.Len(t, stderrEntries(t, logs), 2)
}

func TestTheStderrOfACrashIsAWarning(t *testing.T) {
	proc, logs := launch(t, "", time.Minute)
	started(t, proc)

	require.NoError(t, proc.Send(t.Context(), send("crash")))

	drain(proc)
	require.Error(t, proc.Wait())
	assert.Equal(t, []stderrEntry{{Level: "warn", Lines: 1, Bytes: 18}}, stderrEntries(t, logs))
}

func TestTheStderrOfACrashIsAWarningEvenOnceLogged(t *testing.T) {
	proc, logs := launchWith(t, config.Config{}, "", runner.Options{Grace: time.Minute})
	started(t, proc)
	require.NoError(t, proc.Send(t.Context(), send("late crash")))
	require.Eventually(t, func() bool { return len(stderrEntries(t, logs)) == 1 }, 5*time.Second, 10*time.Millisecond)

	require.NoError(t, proc.Send(t.Context(), send("now")))

	drain(proc)
	require.Error(t, proc.Wait())
	assert.Equal(t, []stderrEntry{{Level: "debug", Lines: 1, Bytes: 18}, {Level: "warn", Lines: 1, Bytes: 18}},
		stderrEntries(t, logs))
}

func TestTheStderrOfARunnerKilledIsAWarning(t *testing.T) {
	proc, logs := launchWith(t, config.Config{}, "stubborn", runner.Options{Grace: 200 * time.Millisecond})
	started(t, proc)

	require.NoError(t, proc.Send(t.Context(), send("stderr")))
	require.Eventually(t, func() bool { return len(stderrEntries(t, logs)) == 1 }, 5*time.Second, 10*time.Millisecond)
	require.NoError(t, proc.Stop(t.Context()))

	require.Error(t, proc.Wait())
	entries := stderrEntries(t, logs)
	require.Len(t, entries, 2)
	assert.Equal(t, "warn", entries[1].Level)
}

func TestSendGivesUpOnARunnerThatDoesNotRead(t *testing.T) {
	proc, _ := launch(t, "deaf", time.Minute)
	started(t, proc)
	ctx, cancel := context.WithTimeout(t.Context(), 100*time.Millisecond)
	defer cancel()

	err := proc.Send(ctx, send(strings.Repeat("x", 1<<20)))

	require.ErrorIs(t, err, context.DeadlineExceeded)
	drain(proc)
	require.Error(t, proc.Wait(), "a runner left with half a command is killed")
}

// stopsQuickly runs Stop and fails when it does not return within a few seconds.
func stopsQuickly(t *testing.T, ctx context.Context, proc runner.Process) {
	t.Helper()
	stopped := make(chan error, 1)
	go func() { stopped <- proc.Stop(ctx) }()
	select {
	case err := <-stopped:
		require.NoError(t, err)
	case <-time.After(5 * time.Second):
		require.FailNow(t, "Stop did not return")
	}
}

func TestStopKillsARunnerBehindABlockedSend(t *testing.T) {
	proc, _ := launch(t, "deaf", 100*time.Millisecond)
	started(t, proc)
	sent := make(chan error, 1)
	go func() { sent <- proc.Send(context.Background(), send(strings.Repeat("x", 1<<20))) }()
	time.Sleep(50 * time.Millisecond)
	ctx, cancel := context.WithTimeout(t.Context(), 300*time.Millisecond)
	defer cancel()

	stopsQuickly(t, ctx, proc)

	require.Error(t, <-sent)
	drain(proc)
	require.ErrorContains(t, proc.Wait(), "killed")
}

func TestStopKillsARunnerWhosePipeIsFullOfWholeFrames(t *testing.T) {
	proc, _ := launch(t, "deaf", 100*time.Millisecond)
	started(t, proc)
	// Frames under PIPE_BUF are written whole or not at all: the first one refused leaves the
	// pipe full of whole frames, and the runner alive.
	for {
		ctx, cancel := context.WithTimeout(t.Context(), 20*time.Millisecond)
		err := proc.Send(ctx, send(strings.Repeat("x", 100)))
		cancel()
		if err != nil {
			require.ErrorIs(t, err, context.DeadlineExceeded)
			break
		}
	}
	select {
	case <-proc.Done():
		require.FailNow(t, "the runner died before Stop")
	default:
	}

	stopsQuickly(t, context.Background(), proc)

	drain(proc)
	require.ErrorContains(t, proc.Wait(), "killed")
}

func TestSendRefusesADoneContext(t *testing.T) {
	proc, _ := launch(t, "", time.Minute)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	require.ErrorIs(t, proc.Send(ctx, send("late")), context.Canceled)
}

func TestTheRunnerDiesWithTheContextOfItsLaunch(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	proc, err := runner.NewLauncher(config.Config{}, path(fakeRunner), inherited, zerolog.Nop()).Launch(ctx, &runnerv1.Start{Model: "stubborn"})
	require.NoError(t, err)

	cancel()

	drain(proc)
	require.ErrorContains(t, proc.Wait(), "killed")
}

func TestLaunchFailsWithoutARunner(t *testing.T) {
	_, err := runner.NewLauncher(config.Config{}, failingLocator{}, inherited, zerolog.Nop()).Launch(t.Context(), &runnerv1.Start{})

	require.ErrorIs(t, err, runner.ErrNotFound)
}

func TestLaunchFailsWhenTheRunnerCannotStart(t *testing.T) {
	notExecutable := filepath.Join(t.TempDir(), "hubloo-runner")
	require.NoError(t, os.WriteFile(notExecutable, nil, 0o600))

	_, err := runner.NewLauncher(config.Config{}, path(notExecutable), inherited, zerolog.Nop()).Launch(t.Context(), &runnerv1.Start{})

	require.ErrorContains(t, err, "start the runner")
}

func TestLaunchRefusesAStartOverTheFrameLimit(t *testing.T) {
	start := &runnerv1.Start{SystemPromptAppend: strings.Repeat("x", 64<<20)}

	_, err := runner.NewLauncher(config.Config{}, path(fakeRunner), inherited, zerolog.Nop()).Launch(t.Context(), start)

	require.ErrorIs(t, err, frame.ErrTooLarge)
}

func TestSendRefusesACommandOverTheFrameLimit(t *testing.T) {
	proc, _ := launch(t, "", time.Minute)

	require.ErrorIs(t, proc.Send(t.Context(), send(strings.Repeat("x", 64<<20))), frame.ErrTooLarge)
}

func TestTheRunnerRunsInTheEnvironmentOfTheUserAndIsGivenTheVariablesOfTheSession(t *testing.T) {
	resolved := "/resolved/bin" + string(os.PathListSeparator) + os.Getenv("PATH")
	env := append(environ{}, inherited...)
	env = append(env, "PATH="+resolved, "KEEP=user")
	start := &runnerv1.Start{Cwd: "/work", Env: map[string]string{"KEEP": "session"}}

	proc, err := runner.NewLauncher(config.Config{}, path(fakeRunner), env, zerolog.Nop()).Launch(t.Context(), start)
	require.NoError(t, err)
	t.Cleanup(func() { _ = proc.Stop(context.Background()) })

	next(t, proc)
	assert.Contains(t, next(t, proc).GetAgentMessage().GetJson(), `"env":{"KEEP":"session"}`,
		"the variables of the session reach the runner, which sets them over its own")
	require.NoError(t, proc.Send(t.Context(), send("env PATH")))
	assert.Equal(t, "PATH="+resolved, next(t, proc).GetAgentMessage().GetJson())
	require.NoError(t, proc.Send(t.Context(), send("env KEEP")))
	assert.Equal(t, "KEEP=user", next(t, proc).GetAgentMessage().GetJson())
}
