package claudecode_test

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/executor"
	"github.com/hubloo/hubloo/internal/executor/claudecode"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/remember"
	"github.com/hubloo/hubloo/internal/runner"
	runnermocks "github.com/hubloo/hubloo/internal/runner/mocks"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/internal/worksite/colony"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// process is a runner the test plays.
type process struct {
	events  chan *runnerv1.Event
	sendErr error
	stopErr error
	waitErr error
	// alive, when set, keeps Wait from returning until the runner is stopped, as a runner that
	// closed its output but lives on.
	alive chan struct{}
	// closeOnStop closes the events when the runner is stopped, as a real one exits.
	closeOnStop bool

	mu       sync.Mutex
	commands []*runnerv1.Command
	closed   bool
	stops    int
}

func newProcess() *process {
	return &process{events: make(chan *runnerv1.Event, 16), closeOnStop: true}
}

func (p *process) Send(_ context.Context, command *runnerv1.Command) error {
	if p.sendErr != nil {
		return p.sendErr
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	p.commands = append(p.commands, command)
	return nil
}

func (p *process) Events() <-chan *runnerv1.Event { return p.events }

func (p *process) Wait() error {
	if p.alive != nil {
		<-p.alive
	}
	return p.waitErr
}

func (p *process) Stop(context.Context) error {
	p.mu.Lock()
	p.stops++
	if p.alive != nil && p.stops == 1 {
		close(p.alive)
	}
	p.mu.Unlock()
	if p.stopErr != nil {
		return p.stopErr
	}
	if p.closeOnStop {
		p.close()
	}
	return nil
}

func (p *process) close() {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		p.closed = true
		close(p.events)
	}
}

func (p *process) sent() []*runnerv1.Command {
	p.mu.Lock()
	defer p.mu.Unlock()
	return append([]*runnerv1.Command(nil), p.commands...)
}

// launcher hands out one process and records how it was started.
type launcher struct {
	process *process
	err     error
	start   *runnerv1.Start
	ctx     context.Context
}

func (l *launcher) Launch(ctx context.Context, start *runnerv1.Start) (claudecode.Process, error) {
	l.start, l.ctx = start, ctx
	if l.err != nil {
		return nil, l.err
	}
	return l.process, nil
}

type harness struct {
	tools   agenttools.Registry
	process *process
	run     executor.Run
	ticks   chan time.Time
	// requests is how many requests of the run the test has awaited.
	requests int
}

const testTimeout = 5 * time.Second

func startRun(t *testing.T) *harness {
	t.Helper()
	return startRunAs(t, executor.Spec{SessionID: "ses_1", Cwd: "/tmp"})
}

func startRunAs(t *testing.T, spec executor.Spec) *harness {
	t.Helper()
	return startRunWith(t, spec, newTools(t))
}

// startRunWith starts the run of spec, whose agent may call the tools of registry.
func startRunWith(t *testing.T, spec executor.Spec, registry agenttools.Registry) *harness {
	t.Helper()
	h := &harness{process: newProcess(), ticks: make(chan time.Time), tools: registry}
	n := 0
	exec := claudecode.NewExecutorWithOptions(&launcher{process: h.process}, h.tools, claudecode.Options{
		StallAfter: 30 * time.Second,
		Now:        func() time.Time { return time.Unix(0, 0) },
		Every:      func(time.Duration) (<-chan time.Time, func()) { return h.ticks, func() {} },
		NewID:      func() string { n++; return fmt.Sprintf("itm_%d", n) },
	})
	run, err := exec.Start(t.Context(), spec)
	require.NoError(t, err)
	h.run = run
	assert.Equal(t, executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_STARTING}, h.next(t))
	return h
}

func (h *harness) next(t *testing.T) executor.Update {
	t.Helper()
	select {
	case u, ok := <-h.run.Updates():
		require.True(t, ok, "updates closed")
		return u
	case <-time.After(testTimeout):
		require.FailNow(t, "no update")
		return nil
	}
}

func (h *harness) closed(t *testing.T) {
	t.Helper()
	select {
	case u, ok := <-h.run.Updates():
		require.False(t, ok, "unexpected update %v", u)
	case <-time.After(testTimeout):
		require.FailNow(t, "updates not closed")
	}
}

// checker answers a report of claude, or fails.
type checker struct {
	report compat.Report
	err    error
	calls  int
}

func (c *checker) Check(context.Context) (compat.Report, error) {
	c.calls++
	return c.report, c.err
}

// found is a machine whose claude is supported.
var found = &checker{report: compat.Report{ClaudePath: "/opt/homebrew/bin/claude", Status: compat.StatusOK}}

func TestStartGivesTheRunnerTheClaudeTheCheckerFinds(t *testing.T) {
	c := &checker{report: compat.Report{ClaudePath: "/Users/me/.local/bin/claude", Status: compat.StatusNewer}}
	l := &launcher{process: newProcess()}
	exec := claudecode.NewExecutor(l, newTools(t), c, config.Config{}, nil)

	run, err := exec.Start(t.Context(), executor.Spec{})
	require.NoError(t, err)
	require.NoError(t, run.Stop(t.Context()))

	assert.Equal(t, "/Users/me/.local/bin/claude", l.start.GetClaudePath())
	assert.Equal(t, 1, c.calls, "claude is checked at each start")
}

func TestStartRefusesAMissingOrTooOldClaude(t *testing.T) {
	cases := map[string]struct {
		checker *checker
		want    error
	}{
		"missing":   {&checker{report: compat.Report{Status: compat.StatusNotFound}}, compat.ErrClaudeNotFound},
		"too old":   {&checker{report: compat.Report{ClaudePath: "/c", ClaudeVersion: "1.0", Status: compat.StatusTooOld}}, compat.ErrClaudeTooOld},
		"unchecked": {&checker{err: compat.ErrVersionUnreadable}, compat.ErrVersionUnreadable},
	}
	for name, c := range cases {
		l := &launcher{process: newProcess()}

		_, err := claudecode.NewExecutor(l, newTools(t), c.checker, config.Config{}, nil).Start(t.Context(), executor.Spec{})

		require.ErrorIs(t, err, c.want, name)
		assert.Nil(t, l.start, name)
	}
}

func TestANewSessionIDIsAUUID(t *testing.T) {
	exec := claudecode.NewExecutor(&launcher{}, newTools(t), found, config.Config{}, nil)

	first, err := exec.NewSessionID()
	require.NoError(t, err)
	second, err := exec.NewSessionID()
	require.NoError(t, err)

	assert.Regexp(t, `^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`, first)
	assert.NotEqual(t, first, second)
}

func TestStartGivesANewSessionItsIdentifierAndResumesWithoutIt(t *testing.T) {
	for _, c := range []struct{ resume, want string }{{"", "9d3c2b1a-4e5f-4a6b-8c7d-1e2f3a4b5c6d"}, {"claude-1", ""}} {
		l := &launcher{process: newProcess()}

		run, err := claudecode.NewExecutor(l, newTools(t), found, config.Config{}, nil).Start(t.Context(), executor.Spec{
			Resume: c.resume, AgentSessionID: "9d3c2b1a-4e5f-4a6b-8c7d-1e2f3a4b5c6d",
		})
		require.NoError(t, err)
		require.NoError(t, run.Stop(t.Context()))

		assert.Equal(t, c.want, l.start.GetSessionId())
		assert.Equal(t, c.resume, l.start.GetResume())
	}
}

func TestStartGivesTheAgentTheFoldersItWorksInBesidesItsOwn(t *testing.T) {
	l := &launcher{process: newProcess()}

	run, err := claudecode.NewExecutor(l, newTools(t), found, config.Config{}, nil).Start(t.Context(), executor.Spec{
		Cwd: "/work/api", AdditionalDirectories: []string{"/work/app"}, ReadOnlyDirectories: []string{"/work/site"},
	})
	require.NoError(t, err)
	require.NoError(t, run.Stop(t.Context()))

	assert.Equal(t, "/work/api", l.start.GetCwd())
	assert.Equal(t, []string{"/work/app"}, l.start.GetAdditionalDirectories())
	assert.Equal(t, []string{"/work/site"}, l.start.GetReadOnlyDirectories())
}

func TestARunnerThatClosedItsOutputButLivesOnIsKilled(t *testing.T) {
	p := newProcess()
	p.alive = make(chan struct{})
	p.closeOnStop = false
	run, err := claudecode.NewExecutorWithOptions(&launcher{process: p}, newTools(t), claudecode.Options{
		ExitWait: time.Millisecond,
	}).Start(t.Context(), executor.Spec{})
	require.NoError(t, err)

	p.close()

	var exited executor.Exited
	for u := range run.Updates() {
		if e, ok := u.(executor.Exited); ok {
			exited = e
		}
	}
	assert.Equal(t, executor.Exited{Reason: executor.ExitLost, Error: "the runner closed its output but did not exit: killed"}, exited)
	p.mu.Lock()
	defer p.mu.Unlock()
	assert.Equal(t, 1, p.stops)
}

func TestAClaimedSessionWhoseConversationExistsIsResumed(t *testing.T) {
	projects := t.TempDir()
	require.NoError(t, os.MkdirAll(filepath.Join(projects, "-work"), 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(projects, "-work", "9d3c2b1a-4e5f-4a6b-8c7d-1e2f3a4b5c6d.jsonl"), nil, 0o600))
	for id, want := range map[string]string{
		"9d3c2b1a-4e5f-4a6b-8c7d-1e2f3a4b5c6d": "9d3c2b1a-4e5f-4a6b-8c7d-1e2f3a4b5c6d",
		"00000000-0000-4000-8000-000000000001": "",
	} {
		l := &launcher{process: newProcess()}
		exec := claudecode.NewExecutor(l, newTools(t), found, config.Config{ClaudeProjectsDir: projects}, nil)

		run, err := exec.Start(t.Context(), executor.Spec{AgentSessionID: id})
		require.NoError(t, err)
		require.NoError(t, run.Stop(t.Context()))

		assert.Equal(t, want, l.start.GetResume(), id)
		if want == "" {
			assert.Equal(t, id, l.start.GetSessionId())
		} else {
			assert.Empty(t, l.start.GetSessionId())
		}
	}
}

func TestKindIsClaudeCode(t *testing.T) {
	assert.Equal(t, "claude_code", claudecode.NewExecutor(&launcher{}, newTools(t), found, config.Config{}, nil).Kind())
}

func TestStartGivesTheRunnerTheSpec(t *testing.T) {
	l := &launcher{process: newProcess()}
	exec := claudecode.NewExecutorWithOptions(l, newTools(t), claudecode.Options{ClaudePath: "/usr/local/bin/claude"})

	run, err := exec.Start(t.Context(), executor.Spec{
		SessionID: "ses_1", Cwd: "/code/api", Resume: "9d3c",
		Settings: &hubloov1.SessionSettings{
			Model: "claude-opus-5-5", Effort: "high", PermissionMode: "plan",
			Env:                map[string]string{"ANTHROPIC_BASE_URL": "https://gateway"},
			ClaudeSettingsJson: `{"permissions":{"allow":["Bash(npm test)"]}}`,
		},
		SystemPromptAppend: "  Answer in French.  ",
	})

	require.NoError(t, err)
	assert.Equal(t, "/code/api", l.start.GetCwd())
	assert.Equal(t, "9d3c", l.start.GetResume())
	assert.Equal(t, "claude-opus-5-5", l.start.GetModel())
	assert.Equal(t, "high", l.start.GetEffort())
	assert.Equal(t, "plan", l.start.GetPermissionMode())
	assert.Equal(t, map[string]string{"ANTHROPIC_BASE_URL": "https://gateway"}, l.start.GetEnv())
	assert.Equal(t, "/usr/local/bin/claude", l.start.GetClaudePath())
	assert.True(t, strings.HasPrefix(l.start.GetSystemPromptAppend(), claudecode.SystemPrompt()))
	assert.True(t, strings.HasSuffix(l.start.GetSystemPromptAppend(), "\nAnswer in French.\n"))
	assert.JSONEq(t, `{"permissions":{"allow":["Bash(npm test)"]}}`, l.start.GetClaudeSettingsJson())
	require.NoError(t, run.Stop(t.Context()))
}

func TestStartGivesTheRunnerTheEnvironmentOfColony(t *testing.T) {
	settings := &hubloov1.SessionSettings{Env: map[string]string{
		"ANTHROPIC_BASE_URL": "https://gateway", claudecode.ColonyEnvironmentVariable: "chosen-by-the-user",
	}}
	for name, tc := range map[string]struct {
		site     worksite.Site
		settings *hubloov1.SessionSettings
		want     map[string]string
	}{
		"an environment of Colony": {
			site:     worksite.Site{Provider: colony.Name, Name: "ses-one", Dir: "/colony/envs/ses-one"},
			settings: settings,
			want: map[string]string{
				"ANTHROPIC_BASE_URL": "https://gateway", claudecode.ColonyEnvironmentVariable: "ses-one",
			},
		},
		"an environment of Colony, the settings giving no variable": {
			site: worksite.Site{Provider: colony.Name, Name: "ses-one"},
			want: map[string]string{claudecode.ColonyEnvironmentVariable: "ses-one"},
		},
		"the folder of the session": {
			settings: &hubloov1.SessionSettings{Env: map[string]string{"ANTHROPIC_BASE_URL": "https://gateway"}},
			want:     map[string]string{"ANTHROPIC_BASE_URL": "https://gateway"},
		},
		"a site of another provider": {
			site:     worksite.Site{Provider: "other", Name: "x"},
			settings: &hubloov1.SessionSettings{},
		},
	} {
		t.Run(name, func(t *testing.T) {
			l := &launcher{process: newProcess()}
			exec := claudecode.NewExecutorWithOptions(l, newTools(t), claudecode.Options{ClaudePath: "/usr/local/bin/claude"})

			run, err := exec.Start(t.Context(), executor.Spec{Cwd: tc.site.Dir, Worksite: tc.site, Settings: tc.settings})

			require.NoError(t, err)
			assert.Equal(t, tc.want, l.start.GetEnv())
			require.NoError(t, run.Stop(t.Context()))
		})
	}
	assert.Equal(t, "chosen-by-the-user", settings.GetEnv()[claudecode.ColonyEnvironmentVariable],
		"the settings of the session are left as they are")
}

// plugger plugs what the test sets into every agent, and records the sessions it was asked about.
type plugger struct {
	plugged remember.Plugged

	mu       sync.Mutex
	sessions []remember.Session
}

func (p *plugger) ClaudeCode(_ context.Context, session remember.Session) remember.Plugged {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.sessions = append(p.sessions, session)
	return p.plugged
}

func (p *plugger) Warm(user.UserRepository) {}

func (p *plugger) Close() {}

func TestStartPlugsRememberIntoTheAgentOfAUserWhoJoinedIt(t *testing.T) {
	hooks := `{"SessionStart":[{"hooks":[{"type":"command","command":"/go/bin/remember hook session-start"}]}]}`
	servers := `{"remember":{"type":"stdio","command":"/go/bin/remember","args":["mcp"]}}`
	settings := &hubloov1.SessionSettings{
		Env: map[string]string{
			"ANTHROPIC_API_KEY": "sk-key", "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "0",
			claudecode.ColonyEnvironmentVariable: "chosen-by-the-user",
		},
		ClaudeSettingsJson: `{"model":"claude-opus-5-5"}`,
	}
	p := &plugger{plugged: remember.Plugged{
		Env: map[string]string{
			"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1", remember.HomeVariable: "/data/remember/usr_1",
			claudecode.ColonyEnvironmentVariable: "from-the-plug",
		},
		Hooks: []byte(hooks), MCPServers: []byte(servers),
	}}
	l := &launcher{process: newProcess()}
	claude := &checker{report: compat.Report{ClaudePath: "/opt/homebrew/bin/claude", ClaudeVersion: "2.1.332", Status: compat.StatusOK}}
	exec := claudecode.NewExecutor(l, newTools(t), claude, config.Config{}, p)

	run, err := exec.Start(t.Context(), executor.Spec{
		UserID: "usr_1", Settings: settings, Worksite: worksite.Site{Provider: colony.Name, Name: "ses-one"},
	})

	require.NoError(t, err)
	assert.Equal(t, map[string]string{
		"ANTHROPIC_API_KEY": "sk-key", "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1",
		remember.HomeVariable: "/data/remember/usr_1", claudecode.ColonyEnvironmentVariable: "ses-one",
	}, l.start.GetEnv())
	assert.JSONEq(t, hooks, l.start.GetPlug().GetHooksJson())
	assert.JSONEq(t, servers, l.start.GetPlug().GetMcpServersJson())
	assert.JSONEq(t, `{"model":"claude-opus-5-5"}`, l.start.GetClaudeSettingsJson(), "the settings of the user stay theirs")
	assert.Equal(t, []remember.Session{{UserID: "usr_1", Env: settings.GetEnv(), ClaudeVersion: "2.1.332"}}, p.sessions,
		"the plugger is told the credentials of the session and the claude it runs")
	assert.Equal(t, "0", settings.GetEnv()["CLAUDE_CODE_DISABLE_AUTO_MEMORY"], "the settings of the session are left as they are")
	require.NoError(t, run.Stop(t.Context()))
}

func TestStartPlugsTheVariablesAloneWhenTheSettingsOfClaudeCodeHoldRemember(t *testing.T) {
	p := &plugger{plugged: remember.Plugged{Env: map[string]string{"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"}}}
	l := &launcher{process: newProcess()}
	exec := claudecode.NewExecutorWithOptions(l, newTools(t), claudecode.Options{ClaudePath: "/usr/local/bin/claude", Remember: p})

	run, err := exec.Start(t.Context(), executor.Spec{UserID: "usr_1"})

	require.NoError(t, err)
	assert.Equal(t, map[string]string{"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"}, l.start.GetEnv())
	assert.Nil(t, l.start.GetPlug())
	require.NoError(t, run.Stop(t.Context()))
}

func TestStartTellsThePluggerOfAnAgentAside(t *testing.T) {
	env := map[string]string{"ANTHROPIC_API_KEY": "sk-key"}
	p := &plugger{plugged: remember.Plugged{Env: map[string]string{remember.HomeVariable: "/data/remember/usr_1"}}}
	l := &launcher{process: newProcess()}
	exec := claudecode.NewExecutorWithOptions(l, newTools(t), claudecode.Options{ClaudePath: "/usr/local/bin/claude", Remember: p})

	run, err := exec.Start(t.Context(), executor.Spec{UserID: "usr_1", Aside: true, Settings: &hubloov1.SessionSettings{Env: env}})

	require.NoError(t, err)
	assert.Equal(t, map[string]string{"ANTHROPIC_API_KEY": "sk-key", remember.HomeVariable: "/data/remember/usr_1"},
		l.start.GetEnv(), "the agent aside keeps to the home of its user")
	assert.Nil(t, l.start.GetPlug())
	assert.Equal(t, []remember.Session{{UserID: "usr_1", Env: env, Aside: true}}, p.sessions)
	require.NoError(t, run.Stop(t.Context()))
}

func TestStartAsksThePluggerNothingWhenTheAgentCannotStart(t *testing.T) {
	p := &plugger{}
	tooOld := &checker{report: compat.Report{ClaudePath: "/c", ClaudeVersion: "1.0", Status: compat.StatusTooOld}}

	_, err := claudecode.NewExecutor(&launcher{process: newProcess()}, newTools(t), tooOld, config.Config{}, p).
		Start(t.Context(), executor.Spec{UserID: "usr_1"})

	require.ErrorIs(t, err, compat.ErrClaudeTooOld)
	assert.Empty(t, p.sessions, "no credentials go to remember for an agent that does not start")
}

func TestStartNeverGivesTheRunnerTheCredentials(t *testing.T) {
	l := &launcher{process: newProcess()}

	run, err := claudecode.NewExecutor(l, newTools(t), found, config.Config{}, nil).Start(t.Context(), executor.Spec{
		Settings: &hubloov1.SessionSettings{
			Model:              "claude-opus-5-5",
			Env:                map[string]string{"ANTHROPIC_BASE_URL": "https://gateway"},
			Credentials:        map[string]string{"github": "ghp_never-in-the-runner"},
			ClaudeSettingsJson: `{"model":"claude-opus-5-5"}`,
		},
	})

	require.NoError(t, err)
	encoded, err := proto.Marshal(l.start)
	require.NoError(t, err)
	assert.NotContains(t, string(encoded), "ghp_never-in-the-runner")
	require.NoError(t, run.Stop(t.Context()))
}

func TestTheRunnerLauncherStartsTheRunnersOfTheSupervisor(t *testing.T) {
	supervisor := runnermocks.NewLauncher(t)
	process := runnermocks.NewProcess(t)
	start := &runnerv1.Start{Cwd: "/work"}
	supervisor.EXPECT().Launch(mock.Anything, start).Return(process, nil)

	got, err := claudecode.NewRunnerLauncher(supervisor).Launch(t.Context(), start)

	require.NoError(t, err)
	assert.Same(t, process, got)
}

func TestStartWithoutExtraPromptGivesTheOwnOnly(t *testing.T) {
	l := &launcher{process: newProcess()}

	run, err := claudecode.NewExecutor(l, newTools(t), found, config.Config{}, nil).Start(t.Context(), executor.Spec{})

	require.NoError(t, err)
	assert.Equal(t, claudecode.SystemPrompt(), l.start.GetSystemPromptAppend())
	assert.Empty(t, l.start.GetModel())
	require.NoError(t, run.Stop(t.Context()))
}

func TestStartFailsWhenTheRunnerDoesNotLaunch(t *testing.T) {
	_, err := claudecode.NewExecutor(&launcher{err: errors.New("no claude")}, newTools(t), found, config.Config{}, nil).Start(t.Context(), executor.Spec{})

	require.ErrorContains(t, err, "launch the runner: no claude")
}

func TestTheDefaultIdentifiersAreItemTypeIDs(t *testing.T) {
	p := newProcess()
	run, err := claudecode.NewExecutor(&launcher{process: p}, newTools(t), found, config.Config{}, nil).Start(t.Context(), executor.Spec{})
	require.NoError(t, err)
	<-run.Updates()

	require.NoError(t, run.Send(t.Context(), "c1", "hello", nil, false))

	up, ok := (<-run.Updates()).(executor.ItemUpserted)
	require.True(t, ok)
	assert.True(t, id.HasPrefix(up.Item.GetId(), "itm"))
	require.NoError(t, run.Stop(t.Context()))
}

func TestSendGivesTheMessageAndAddsItsItem(t *testing.T) {
	h := startRun(t)

	require.NoError(t, h.run.Send(t.Context(), "c1", "Fix the login", nil, false))
	require.NoError(t, h.run.Send(t.Context(), "c1", "Fix the login", nil, false))

	up, ok := h.next(t).(executor.ItemUpserted)
	require.True(t, ok)
	assert.Equal(t, "Fix the login", up.Item.GetUserMessage().GetText())
	assert.Equal(t, "ses_1", up.Item.GetSessionId())
	assert.Equal(t, executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_WORKING}, h.next(t))
	commands := h.process.sent()
	require.Len(t, commands, 1)
	assert.Equal(t, "c1", commands[0].GetSend().GetId())
	assert.Equal(t, "Fix the login", commands[0].GetSend().GetText())
}

func TestSendGivesTheImagesAndKeepsTheirPreviewsOnItsItem(t *testing.T) {
	h := startRun(t)
	preview := &hubloov1.ImagePreview{MediaType: "image/jpeg", Data: []byte("small"), Width: 1200, Height: 800}
	images := []executor.Image{
		{MediaType: "image/png", Data: []byte("first"), Preview: preview},
		{MediaType: "image/webp", Data: []byte("second"), Preview: preview},
	}

	require.NoError(t, h.run.Send(t.Context(), "c1", "What is wrong here?", images, false))

	up, ok := h.next(t).(executor.ItemUpserted)
	require.True(t, ok)
	got := up.Item.GetUserMessage()
	assert.Equal(t, "What is wrong here?", got.GetText())
	require.Len(t, got.GetImages(), 2)
	assert.True(t, proto.Equal(preview, got.GetImages()[0]))
	commands := h.process.sent()
	require.Len(t, commands, 1)
	sent := commands[0].GetSend().GetImages()
	require.Len(t, sent, 2)
	assert.Equal(t, "image/png", sent[0].GetMediaType())
	assert.Equal(t, []byte("first"), sent[0].GetData())
	assert.Equal(t, "image/webp", sent[1].GetMediaType())
	assert.Equal(t, []byte("second"), sent[1].GetData())
}

func TestSendNowAsksTheRunnerForTheNextTurn(t *testing.T) {
	h := startRun(t)
	require.NoError(t, h.run.Send(t.Context(), "c1", "Fix the login", nil, false))

	require.NoError(t, h.run.Send(t.Context(), "c2", "Stop, do this instead", nil, true))

	commands := h.process.sent()
	require.Len(t, commands, 2)
	assert.False(t, commands[0].GetSend().GetNow())
	assert.Equal(t, "c2", commands[1].GetSend().GetId())
	assert.True(t, commands[1].GetSend().GetNow())
}

func TestSendNowLeavesAnIdleAgentAlone(t *testing.T) {
	h := startRun(t)

	require.NoError(t, h.run.Send(t.Context(), "c1", "Fix the login", nil, true))

	commands := h.process.sent()
	require.Len(t, commands, 1)
	assert.NotNil(t, commands[0].GetSend())
}

func TestSendFailsWhenTheRunnerDoesNotListen(t *testing.T) {
	h := startRun(t)
	h.process.sendErr = errors.New("broken pipe")

	err := h.run.Send(t.Context(), "c1", "hello", nil, false)

	require.ErrorContains(t, err, "send a command to the runner: broken pipe")
	h.process.sendErr = nil
	require.NoError(t, h.run.Send(t.Context(), "c1", "hello", nil, false))
	up, ok := h.next(t).(executor.ItemUpserted)
	require.True(t, ok)
	assert.Equal(t, "hello", up.Item.GetUserMessage().GetText())
}

func TestCommandsReachTheRunner(t *testing.T) {
	h := startRun(t)

	require.NoError(t, h.run.Interrupt(t.Context(), nil))
	require.NoError(t, h.run.SetModel(t.Context(), "sonnet[1m]"))
	require.NoError(t, h.run.SetPermissionMode(t.Context(), "acceptEdits"))

	commands := h.process.sent()
	require.Len(t, commands, 3)
	assert.NotNil(t, commands[0].GetInterrupt())
	assert.Equal(t, "sonnet[1m]", commands[1].GetSetModel().GetModel())
	assert.Equal(t, "acceptEdits", commands[2].GetSetPermissionMode().GetMode())
}

func TestAStopAndASendNowNameTheMessagesAsTheAgentKnowsThem(t *testing.T) {
	h := startRun(t)
	require.NoError(t, h.run.Send(t.Context(), "c1", "first", nil, false))
	require.NoError(t, h.run.SendAgain(t.Context(), "c2", "given again", nil))
	require.NoError(t, h.run.Send(t.Context(), "c3", "waiting", nil, false))
	nower, ok := h.run.(executor.NowSender)
	require.True(t, ok)

	require.NoError(t, h.run.Interrupt(t.Context(), []string{"c2", "c3"}))
	require.NoError(t, nower.SendNow(t.Context(), "c2"))

	commands := h.process.sent()
	again := commands[1].GetSend().GetId()
	assert.NotEqual(t, "c2", again, "a message given again goes under an identifier of its own")
	assert.Equal(t, []string{again, "c3"}, commands[3].GetInterrupt().GetQueuedIds())
	assert.Equal(t, again, commands[4].GetSendNow().GetMessageId())
}

func TestTheEffortCannotChangeWhileTheAgentRuns(t *testing.T) {
	h := startRun(t)

	require.ErrorIs(t, h.run.SetEffort(t.Context(), "max"), executor.ErrUnsupported)
}

func TestAnswerDecidesAPendingPermission(t *testing.T) {
	h := startRun(t)
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_PermissionRequest{PermissionRequest: &runnerv1.PermissionRequest{
		RequestId: "per_1", ToolName: "Bash", InputJson: `{"command":"ls"}`, ToolUseId: "toolu_1",
	}}}
	pending, ok := h.next(t).(executor.PermissionPending)
	require.True(t, ok)
	assert.Equal(t, "per_1", pending.Request.GetRequestId())
	assert.Equal(t, executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_WAITING}, h.next(t))

	require.ErrorIs(t, h.run.Answer(t.Context(), executor.Answer{RequestID: "per_2", Allow: true}), executor.ErrUnknownPermission)
	require.NoError(t, h.run.Answer(t.Context(), executor.Answer{RequestID: "per_1", Always: true, Message: "not now"}))

	resolved, ok := h.next(t).(executor.PermissionResolved)
	require.True(t, ok)
	assert.False(t, resolved.Allowed)
	decision := h.process.sent()[0].GetPermissionDecision()
	assert.Equal(t, "per_1", decision.GetRequestId())
	assert.False(t, decision.GetAllow())
	assert.True(t, decision.GetAlways())
	assert.Equal(t, "not now", decision.GetMessage())
}

const questionsJSON = `{"questions":[` +
	`{"question":"Which library?","header":"Library","multiSelect":false,"options":[` +
	`{"label":"date-fns","description":"Small"},{"label":"luxon","description":"Zones"}]},` +
	`{"question":"Which features?","header":"Features","multiSelect":true,"options":[` +
	`{"label":"Dark mode","description":""},{"label":"Offline","description":""}]}]}`

// pend has the runner of an idle run ask permissions, and returns the requests the run says wait;
// the run waits for the user from the first.
func (h *harness) pend(t *testing.T, requests ...*runnerv1.PermissionRequest) []*hubloov1.PermissionRequest {
	t.Helper()
	pending := make([]*hubloov1.PermissionRequest, 0, len(requests))
	for i, request := range requests {
		h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_PermissionRequest{PermissionRequest: request}}
		p, ok := h.next(t).(executor.PermissionPending)
		require.True(t, ok)
		pending = append(pending, p.Request)
		if i == 0 {
			assert.Equal(t, executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_WAITING}, h.next(t))
		}
	}
	return pending
}

func TestAnswerGivesTheAgentTheAnswersToItsQuestions(t *testing.T) {
	h := startRun(t)
	request := h.pend(t, &runnerv1.PermissionRequest{RequestId: "per_1", ToolName: "AskUserQuestion", InputJson: questionsJSON})[0]

	assert.Equal(t, hubloov1.PermissionKind_PERMISSION_KIND_QUESTION, request.GetKind())
	require.Len(t, request.GetQuestions(), 2)
	assert.Equal(t, "Library", request.GetQuestions()[0].GetHeader())
	assert.Equal(t, "luxon", request.GetQuestions()[0].GetOptions()[1].GetLabel())
	assert.Equal(t, "Zones", request.GetQuestions()[0].GetOptions()[1].GetDescription())
	assert.False(t, request.GetQuestions()[0].GetMultiSelect())
	assert.True(t, request.GetQuestions()[1].GetMultiSelect())

	require.NoError(t, h.run.Answer(t.Context(), executor.Answer{RequestID: "per_1", Allow: true, Answers: []*hubloov1.QuestionAnswer{
		{Question: "Which library?", Labels: []string{"date-fns"}},
		{Question: "Which features?", Labels: []string{"Dark mode", "Offline"}, Text: " sync too "},
	}}))

	resolved, ok := h.next(t).(executor.PermissionResolved)
	require.True(t, ok)
	assert.True(t, resolved.Allowed)
	decision := h.process.sent()[0].GetPermissionDecision()
	assert.True(t, decision.GetAllow())
	answered := strings.TrimSuffix(questionsJSON, "}") +
		`,"answers":{"Which library?":"date-fns","Which features?":"Dark mode, Offline, sync too"}}`
	assert.JSONEq(t, answered, decision.GetUpdatedInputJson())
	assert.Empty(t, decision.GetUpdatedPermissionsJson())
}

func TestAQuestionTheAppCannotReadIsAskedAsATool(t *testing.T) {
	h := startRun(t)

	requests := h.pend(t,
		&runnerv1.PermissionRequest{RequestId: "per_1", ToolName: "AskUserQuestion", InputJson: `{"questions":[]}`},
		&runnerv1.PermissionRequest{RequestId: "per_2", ToolName: "AskUserQuestion", InputJson: `{"questions":"which?"}`},
	)

	for _, request := range requests {
		assert.Equal(t, hubloov1.PermissionKind_PERMISSION_KIND_TOOL, request.GetKind())
		assert.Empty(t, request.GetQuestions())
	}
}

func TestAlwaysKeepsThePermissionUpdatesTheAgentSuggests(t *testing.T) {
	h := startRun(t)
	suggestions := `[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"npm test"}],"behavior":"allow","destination":"localSettings"}]`
	requests := h.pend(t,
		&runnerv1.PermissionRequest{RequestId: "per_1", ToolName: "Bash", InputJson: `{"command":"npm test"}`, SuggestionsJson: suggestions},
		&runnerv1.PermissionRequest{RequestId: "per_2", ToolName: "Bash", InputJson: `{"command":"npm test"}`, SuggestionsJson: suggestions},
	)
	assert.Equal(t, hubloov1.PermissionKind_PERMISSION_KIND_TOOL, requests[0].GetKind())

	require.NoError(t, h.run.Answer(t.Context(), executor.Answer{RequestID: "per_1", Allow: true, Always: true}))
	require.NoError(t, h.run.Answer(t.Context(), executor.Answer{RequestID: "per_2", Allow: true}))

	sent := h.process.sent()
	require.Len(t, sent, 2)
	assert.True(t, sent[0].GetPermissionDecision().GetAlways())
	assert.Equal(t, suggestions, sent[0].GetPermissionDecision().GetUpdatedPermissionsJson())
	assert.Empty(t, sent[1].GetPermissionDecision().GetUpdatedPermissionsJson())
}

func TestFeedbackSendsThePlanBackToTheAgent(t *testing.T) {
	h := startRun(t)
	request := h.pend(t, &runnerv1.PermissionRequest{
		RequestId: "per_1", ToolName: "ExitPlanMode", InputJson: `{"plan":"## Fix\n\n1. Test it."}`,
	})[0]
	assert.Equal(t, hubloov1.PermissionKind_PERMISSION_KIND_PLAN, request.GetKind())
	assert.Equal(t, "## Fix\n\n1. Test it.", request.GetPlan())

	require.NoError(t, h.run.Answer(t.Context(), executor.Answer{RequestID: "per_1", Feedback: "Test the redirect first."}))

	resolved, ok := h.next(t).(executor.PermissionResolved)
	require.True(t, ok)
	assert.False(t, resolved.Allowed)
	decision := h.process.sent()[0].GetPermissionDecision()
	assert.False(t, decision.GetAllow())
	assert.Equal(t, "Test the redirect first.", decision.GetMessage())
}

func TestAnAnswerThatDoesNotFitItsRequestIsRefused(t *testing.T) {
	h := startRun(t)
	h.pend(t,
		&runnerv1.PermissionRequest{RequestId: "per_q", ToolName: "AskUserQuestion", InputJson: questionsJSON},
		&runnerv1.PermissionRequest{RequestId: "per_b", ToolName: "Bash", InputJson: `{"command":"ls"}`},
	)
	features := &hubloov1.QuestionAnswer{Question: "Which features?", Labels: []string{"Offline"}}
	library := func(labels ...string) []*hubloov1.QuestionAnswer {
		return []*hubloov1.QuestionAnswer{{Question: "Which library?", Labels: labels}, features}
	}

	for name, answer := range map[string]executor.Answer{
		"feedback with allow":       {RequestID: "per_b", Allow: true, Feedback: "later"},
		"answers without allow":     {RequestID: "per_q", Answers: library("luxon")},
		"answers to a tool":         {RequestID: "per_b", Allow: true, Answers: library("luxon")},
		"no answer":                 {RequestID: "per_q", Allow: true},
		"a question left out":       {RequestID: "per_q", Allow: true, Answers: library("luxon")[:1]},
		"a question answered twice": {RequestID: "per_q", Allow: true, Answers: append(library("luxon"), features)},
		"an unknown question":       {RequestID: "per_q", Allow: true, Answers: append(library("luxon"), &hubloov1.QuestionAnswer{Question: "Why?", Text: "because"})},
		"an unknown option":         {RequestID: "per_q", Allow: true, Answers: library("moment")},
		"two options for one":       {RequestID: "per_q", Allow: true, Answers: library("luxon", "date-fns")},
		"an empty answer":           {RequestID: "per_q", Allow: true, Answers: []*hubloov1.QuestionAnswer{{Question: "Which library?", Text: "  "}, features}},
	} {
		require.ErrorIs(t, h.run.Answer(t.Context(), answer), executor.ErrInvalidAnswer, name)
	}

	assert.Empty(t, h.process.sent())
	require.NoError(t, h.run.Answer(t.Context(), executor.Answer{RequestID: "per_q", Allow: true, Answers: library("luxon")}))
	require.NoError(t, h.run.Answer(t.Context(), executor.Answer{RequestID: "per_b", Allow: true}))
}

func TestAnswerFailsWhenTheRunnerDoesNotListen(t *testing.T) {
	h := startRun(t)
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_PermissionRequest{PermissionRequest: &runnerv1.PermissionRequest{RequestId: "per_1"}}}
	h.next(t)
	h.next(t)
	h.process.sendErr = errors.New("broken pipe")

	require.ErrorContains(t, h.run.Answer(t.Context(), executor.Answer{RequestID: "per_1", Allow: true}), "broken pipe")
}

func TestTheClockMakesTheAgentStall(t *testing.T) {
	h := startRun(t)
	require.NoError(t, h.run.Send(t.Context(), "c1", "hello", nil, false))
	h.next(t)
	h.next(t)
	h.next(t)

	h.ticks <- time.Unix(60, 0)

	live, ok := h.next(t).(executor.Live)
	require.True(t, ok)
	assert.Equal(t, hubloov1.ActivityPhase_ACTIVITY_PHASE_STALLED, live.Event.GetActivity().GetPhase())
}

func TestTheRunEndsWithExited(t *testing.T) {
	h := startRun(t)
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_AgentMessage{AgentMessage: &runnerv1.AgentMessage{
		Json: `{"type":"system","subtype":"init","session_id":"9d3c","model":"claude-opus-5-5"}`,
	}}}
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "done"}}}
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_Ready{Ready: &runnerv1.Ready{}}}

	assert.Equal(t, executor.ExecutorSessionKnown{ExecutorSessionID: "9d3c", Model: "claude-opus-5-5"}, h.next(t))
	assert.Equal(t, executor.Exited{Reason: executor.ExitDone}, h.next(t))
	h.closed(t)
	require.ErrorIs(t, h.run.Send(t.Context(), "c1", "hello", nil, false), executor.ErrStopped)
	require.ErrorIs(t, h.run.Interrupt(t.Context(), nil), executor.ErrStopped)
	require.ErrorIs(t, h.run.(executor.NowSender).SendNow(t.Context(), "c1"), executor.ErrStopped)
	require.ErrorIs(t, h.run.Answer(t.Context(), executor.Answer{RequestID: "per_1", Allow: true}), executor.ErrStopped)
	h.process.close()
}

func TestARunnerThatVanishesIsLostWithItsExitStatus(t *testing.T) {
	h := startRun(t)

	h.process.close()

	assert.Equal(t, executor.Exited{Reason: executor.ExitLost, Error: "the runner exited with status 0 without saying why"}, h.next(t))
	h.closed(t)
}

func TestARunnerThatCrashesIsLostWithItsExitStatus(t *testing.T) {
	h := startRun(t)
	h.process.waitErr = errors.New("the runner exited: signal: killed")

	h.process.close()

	assert.Equal(t, executor.Exited{Reason: executor.ExitLost, Error: "the runner exited: signal: killed"}, h.next(t))
	h.closed(t)
}

func TestStopEndsTheRun(t *testing.T) {
	h := startRun(t)

	require.NoError(t, h.run.Stop(t.Context()))

	assert.Equal(t, executor.Exited{Reason: executor.ExitStopped}, h.next(t))
	h.closed(t)
}

func TestStopFailsWhenTheRunnerDoesNotStop(t *testing.T) {
	h := startRun(t)
	h.process.stopErr = errors.New("still running")

	require.ErrorContains(t, h.run.Stop(t.Context()), "stop the runner: still running")
	h.process.close()
}

func TestStopGivesUpWithTheContext(t *testing.T) {
	h := startRun(t)
	h.process.closeOnStop = false
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	require.ErrorIs(t, h.run.Stop(ctx), context.Canceled)
	h.process.close()
}

func TestModuleContributesTheExecutor(t *testing.T) {
	var registry executor.Registry
	app := fxtest.New(t,
		executor.Module,
		claudecode.Module,
		fx.Provide(func() runner.Launcher { return runnermocks.NewLauncher(t) }),
		fx.Provide(func() compat.Checker { return found }),
		fx.Supply(config.Config{}),
		fx.Provide(func() agenttools.Registry { return newTools(t) }),
		fx.Provide(func() remember.Plugger { return &plugger{} }),
		fx.Populate(&registry),
	)
	app.RequireStart().RequireStop()

	got, err := registry.Get(claudecode.Kind)

	require.NoError(t, err)
	assert.Equal(t, claudecode.Kind, got.Kind())
}

func TestTheRunOutlivesTheContextOfStart(t *testing.T) {
	l := &launcher{process: newProcess()}
	ctx, cancel := context.WithCancel(t.Context())

	run, err := claudecode.NewExecutor(l, newTools(t), found, config.Config{}, nil).Start(ctx, executor.Spec{})
	cancel()

	require.NoError(t, err)
	require.NoError(t, l.ctx.Err())
	require.NoError(t, run.Stop(t.Context()))
}

func TestTheExecutorDescribesTheClaudeItWouldRun(t *testing.T) {
	c := &checker{report: compat.Report{ClaudePath: "/Users/me/.local/bin/claude", ClaudeVersion: "2.1.332", Status: compat.StatusOK}}
	describer, ok := claudecode.NewExecutor(&launcher{}, newTools(t), c, config.Config{}, nil).(executor.Describer)
	require.True(t, ok)
	described, err := describer.Describe(t.Context())
	require.NoError(t, err)
	assert.Equal(t, "/Users/me/.local/bin/claude 2.1.332", described)

	broken, ok := claudecode.NewExecutor(&launcher{}, newTools(t), &checker{err: compat.ErrVersionUnreadable}, config.Config{}, nil).(executor.Describer)
	require.True(t, ok)
	_, err = broken.Describe(t.Context())
	require.ErrorIs(t, err, compat.ErrVersionUnreadable)

	fixed, ok := claudecode.NewExecutorWithOptions(&launcher{}, newTools(t), claudecode.Options{ClaudePath: "/bin/claude"}).(executor.Describer)
	require.True(t, ok)
	described, err = fixed.Describe(t.Context())
	require.NoError(t, err)
	assert.Equal(t, "/bin/claude", described)
}
