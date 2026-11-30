package claudecode

import (
	"context"
	"fmt"
	"strings"
	"time"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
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
}

// DefaultExitWait is how long a runner that closed its output is given to exit.
const DefaultExitWait = 5 * time.Second

type claudeCode struct {
	launcher Launcher
	tools    agenttools.Registry
	options  Options
}

// NewExecutor returns the executor of Claude Code on runners started by launcher, whose agents may
// call the tools of registry and run the claude checker finds.
func NewExecutor(launcher Launcher, registry agenttools.Registry, checker compat.Checker) executor.Executor {
	return NewExecutorWithOptions(launcher, registry, Options{Checker: checker})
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

func (c *claudeCode) Start(ctx context.Context, spec executor.Spec) (executor.Run, error) {
	start, err := c.start(spec)
	if err != nil {
		return nil, err
	}
	if start.ClaudePath, err = c.claude(ctx); err != nil {
		return nil, err
	}
	// A launcher ties the runner to the context it is given; the run lasts until Stop instead.
	process, err := c.launcher.Launch(context.WithoutCancel(ctx), start)
	if err != nil {
		return nil, fmt.Errorf("launch the runner: %w", err)
	}
	t := newTranslator(spec.SessionID, c.options.Now, c.options.NewID, c.options.StallAfter, c.hiddenTools())
	ticks, stopTicks := c.options.Every(c.options.StallAfter / 4)
	caller := toolCaller{registry: c.tools, userID: spec.UserID, sessionID: spec.SessionID}
	provider := providerOf(spec.Settings.GetEnv())
	return startRun(context.WithoutCancel(ctx), process, t, caller, provider, ticks, stopTicks, c.options.ExitWait), nil
}

// claude returns the claude executable an agent runs: the one of the options, or the one the
// checker finds, refused when it is missing or too old. A claude newer than the runner was tested
// with is allowed.
func (c *claudeCode) claude(ctx context.Context) (string, error) {
	if c.options.ClaudePath != "" || c.options.Checker == nil {
		return c.options.ClaudePath, nil
	}
	report, err := c.options.Checker.Check(ctx)
	if err != nil {
		return "", fmt.Errorf("check claude: %w", err)
	}
	if err := report.Err(); err != nil {
		return "", fmt.Errorf("check claude: %w", err)
	}
	return report.ClaudePath, nil
}

// hiddenTools are the names under which the agent calls the tools of hubloo, which act on the
// session itself and never show in the conversation.
func (c *claudeCode) hiddenTools() map[string]bool {
	hidden := map[string]bool{}
	for _, tool := range c.tools.Tools() {
		hidden["mcp__"+AgentToolsServer+"__"+tool.Name()] = true
	}
	return hidden
}

// start is the command that starts the runner of spec.
func (c *claudeCode) start(spec executor.Spec) (*runnerv1.Start, error) {
	tools, err := agenttools.Definitions(c.tools)
	if err != nil {
		return nil, fmt.Errorf("describe the tools of hubloo: %w", err)
	}
	prompt := SystemPrompt()
	if extra := strings.TrimSpace(spec.SystemPromptAppend); extra != "" {
		prompt += "\n" + extra + "\n"
	}
	settings := spec.Settings
	return &runnerv1.Start{
		Cwd:                spec.Cwd,
		Resume:             spec.Resume,
		Model:              settings.GetModel(),
		Effort:             settings.GetEffort(),
		PermissionMode:     settings.GetPermissionMode(),
		Env:                settings.GetEnv(),
		SystemPromptAppend: prompt,
		ClaudeSettingsJson: settings.GetClaudeSettingsJson(),
		Tools:              tools,
	}, nil
}
