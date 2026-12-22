package claudecode

import (
	"context"
	"crypto/rand"
	"fmt"
	"maps"
	"strings"
	"time"

	"github.com/hubloo/hubloo/internal/config"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	"github.com/hubloo/hubloo/internal/remember"
	"github.com/hubloo/hubloo/internal/tasktext"
	"github.com/hubloo/hubloo/internal/worksite/colony"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Module provides the executor of Claude Code to the "executors" group, on the runners of the
// supervisor of the service.
var Module = fx.Module("claudecode",
	fx.Provide(fx.Annotate(NewExecutor, fx.ResultTags(`group:"executors"`))),
	fx.Provide(NewRunnerLauncher),
)

// Kind is the kind of the sessions of Claude Code.
const Kind = "claude_code"

// DefaultStallAfter is how long the model may stay silent before the agent shows as stalled.
const DefaultStallAfter = 30 * time.Second

// Options tune the executor; the zero value of a field takes its default.
type Options struct {
	// ClaudePath is the claude executable of the machine; empty takes the one Checker finds.
	ClaudePath string
	// Checker finds claude and checks its version before each start, so that a claude installed or
	// updated while the service runs is the one an agent gets; nil leaves claude to the SDK.
	Checker compat.Checker
	// StallAfter is how long the model may stay silent before the agent shows as stalled.
	StallAfter time.Duration
	// Now is the clock; time.Now by default.
	Now func() time.Time
	// Every returns a channel ticking every d and the function that stops it; a time.Ticker by
	// default.
	Every func(d time.Duration) (<-chan time.Time, func())
	// NewID returns the identifier of a new item; a TypeID with the prefix itm by default.
	NewID func() string
	// ExitWait is how long a runner that closed its output is given to exit before it is killed;
	// DefaultExitWait by default.
	ExitWait time.Duration
	// ProjectsDir is the projects folder of Claude Code, where it keeps a conversation per session;
	// empty never looks there.
	ProjectsDir string
	// LookupTimeout bounds the search of the conversation an agent resumes, which a projects folder
	// on a sleeping mount may hold; DefaultLookupTimeout by default.
	LookupTimeout time.Duration
	// Remember plugs Remember into the agents of the users who joined it on the machine
	// (docs/remember.md); nil plugs nothing.
	Remember remember.Plugger
}

// DefaultLookupTimeout bounds the search of the conversation an agent resumes.
const DefaultLookupTimeout = 2 * time.Second

// DefaultExitWait is how long a runner that closed its output is given to exit.
const DefaultExitWait = 5 * time.Second

type claudeCode struct {
	launcher Launcher
	tools    agenttools.Registry
	options  Options
}

// NewExecutor returns the executor of Claude Code on runners started by launcher, whose agents may
// call the tools of registry and run the claude checker finds, whose conversations live in the
// projects folder of cfg, and into which plugger plugs Remember.
func NewExecutor(
	launcher Launcher, registry agenttools.Registry, checker compat.Checker, cfg config.Config, plugger remember.Plugger,
) executor.Executor {
	return NewExecutorWithOptions(launcher, registry, Options{
		Checker: checker, ProjectsDir: cfg.ClaudeProjectsDir, Remember: plugger,
	})
}

// NewExecutorWithOptions is NewExecutor tuned by options.
func NewExecutorWithOptions(launcher Launcher, registry agenttools.Registry, options Options) executor.Executor {
	if options.StallAfter <= 0 {
		options.StallAfter = DefaultStallAfter
	}
	if options.Now == nil {
		options.Now = time.Now
	}
	if options.Every == nil {
		options.Every = every
	}
	if options.NewID == nil {
		options.NewID = newItemID
	}
	if options.ExitWait <= 0 {
		options.ExitWait = DefaultExitWait
	}
	if options.LookupTimeout <= 0 {
		options.LookupTimeout = DefaultLookupTimeout
	}
	return &claudeCode{launcher: launcher, tools: registry, options: options}
}

func every(d time.Duration) (<-chan time.Time, func()) {
	ticker := time.NewTicker(d)
	return ticker.C, ticker.Stop
}

func newItemID() string {
	itemID, err := id.New("itm")
	if err != nil {
		// The prefix is a valid constant: only a broken source of randomness gets here.
		panic(err)
	}
	return itemID
}

func (c *claudeCode) Kind() string { return Kind }

// NewSessionID returns a random UUID, the form Claude Code takes for the identifier of a session.
func (c *claudeCode) NewSessionID() (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", fmt.Errorf("generate the identifier of a session: %w", err)
	}
	b[6] = b[6]&0x0f | 0x40 // version 4
	b[8] = b[8]&0x3f | 0x80 // the variant of RFC 9562
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16]), nil
}

func (c *claudeCode) Start(ctx context.Context, spec executor.Spec) (executor.Run, error) {
	start, err := c.start(ctx, spec)
	if err != nil {
		return nil, err
	}
	claudeVersion := ""
	if start.ClaudePath, claudeVersion, err = c.claude(ctx); err != nil {
		return nil, err
	}
	plugged := c.plugged(ctx, spec, claudeVersion)
	start.Env = agentEnv(spec, plugged)
	start.Plug = plugOf(plugged)
	// A launcher ties the runner to the context it is given; the run lasts until Stop instead.
	process, err := c.launcher.Launch(context.WithoutCancel(ctx), start)
	if err != nil {
		return nil, fmt.Errorf("launch the runner: %w", err)
	}
	hidden, waiting := agentToolNames(c.tools)
	t := newTranslator(spec.SessionID, c.options.Now, c.options.NewID, c.options.StallAfter, hidden, waiting)
	ticks, stopTicks := c.options.Every(c.options.StallAfter / 4)
	caller := toolCaller{
		registry: c.tools, userID: spec.UserID, sessionID: spec.SessionID, taskID: spec.TaskID, taskRole: spec.TaskRole,
	}
	provider := providerOf(spec.Settings.GetEnv())
	r := startRun(context.WithoutCancel(ctx), process, t, caller, provider, ticks, stopTicks, c.options.ExitWait)
	r.namedModel.Store(spec.Settings.GetModel() != "")
	r.namedEffort.Store(spec.Settings.GetEffort() != "")
	return r, nil
}

// Describe returns the claude executable an agent would run now, with its version when the
// checker finds it.
func (c *claudeCode) Describe(ctx context.Context) (string, error) {
	if c.options.ClaudePath != "" || c.options.Checker == nil {
		return c.options.ClaudePath, nil
	}
	report, err := c.options.Checker.Check(ctx)
	if err != nil {
		return "", fmt.Errorf("check claude: %w", err)
	}
	return report.ClaudePath + " " + report.ClaudeVersion, nil
}

// claude returns the claude executable an agent runs and its version: the one of the options, of
// an unknown version, or the one the checker finds, refused when it is missing or too old. A claude
// newer than the runner was tested with is allowed.
func (c *claudeCode) claude(ctx context.Context) (string, string, error) {
	if c.options.ClaudePath != "" || c.options.Checker == nil {
		return c.options.ClaudePath, "", nil
	}
	report, err := c.options.Checker.Check(ctx)
	if err != nil {
		return "", "", fmt.Errorf("check claude: %w", err)
	}
	if err := report.Err(); err != nil {
		return "", "", fmt.Errorf("check claude: %w", err)
	}
	return report.ClaudePath, report.ClaudeVersion, nil
}

// appended is text as it follows other instructions: a paragraph of its own, nothing when empty.
func appended(text string) string {
	if text = strings.TrimSpace(text); text == "" {
		return ""
	}
	return "\n" + text + "\n"
}

// start is the command that starts the runner of spec.
func (c *claudeCode) start(ctx context.Context, spec executor.Spec) (*runnerv1.Start, error) {
	tools, err := agenttools.Definitions(c.tools.Tools(spec.TaskRole))
	if err != nil {
		return nil, fmt.Errorf("describe the tools of hubloo: %w", err)
	}
	prompt := SystemPrompt() + appended(tasktext.Text(spec.TaskRole)) + appended(spec.SystemPromptAppend)
	settings := spec.Settings
	resume, newID, cwd, err := c.where(ctx, spec)
	if err != nil {
		return nil, err
	}
	return &runnerv1.Start{
		Cwd:                   cwd,
		AdditionalDirectories: spec.AdditionalDirectories,
		ReadOnlyDirectories:   spec.ReadOnlyDirectories,
		Resume:                resume,
		SessionId:             newID,
		Model:                 settings.GetModel(),
		Effort:                settings.GetEffort(),
		PermissionMode:        settings.GetPermissionMode(),
		Env:                   settings.GetEnv(),
		SystemPromptAppend:    prompt,
		ClaudeSettingsJson:    settings.GetClaudeSettingsJson(),
		Tools:                 tools,
	}, nil
}

// plugged returns what plugs Remember into the agent of spec, which runs the claude of
// claudeVersion: for an agent aside, the home of its user alone.
func (c *claudeCode) plugged(ctx context.Context, spec executor.Spec, claudeVersion string) remember.Plugged {
	if c.options.Remember == nil {
		return remember.Plugged{}
	}
	return c.options.Remember.ClaudeCode(ctx, remember.Session{
		UserID: spec.UserID, Env: spec.Settings.GetEnv(), ClaudeVersion: claudeVersion, Aside: spec.Aside,
	})
}

// plugOf is the plug the runner lays into the settings of the agent; nil when nothing is plugged.
func plugOf(plugged remember.Plugged) *runnerv1.Plug {
	if plugged.Hooks == nil && plugged.MCPServers == nil {
		return nil
	}
	return &runnerv1.Plug{HooksJson: string(plugged.Hooks), McpServersJson: string(plugged.MCPServers)}
}

// ColonyEnvironmentVariable names, in the environment of the agent, the environment of Colony it
// works in: the runner judges each shell command of the agent with the guard of Colony when it is
// set (docs/colony.md).
const ColonyEnvironmentVariable = "HUBLOO_COLONY_ENVIRONMENT"

// agentEnv is the environment the session gives its agent, with what plugs Remember into it and the
// environment of Colony it works in, over the variables of the settings: the service decides the
// variables of hubloo, and Remember turns off the memory of Claude Code it replaces.
func agentEnv(spec executor.Spec, plugged remember.Plugged) map[string]string {
	env := spec.Settings.GetEnv()
	inColony := spec.Worksite.Provider == colony.Name && spec.Worksite.Name != ""
	if !inColony && len(plugged.Env) == 0 {
		return env
	}
	env = maps.Clone(env)
	if env == nil {
		env = map[string]string{}
	}
	maps.Copy(env, plugged.Env)
	if inColony {
		env[ColonyEnvironmentVariable] = spec.Worksite.Name
	}
	return env
}
