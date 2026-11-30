package claudecode

import (
	"context"
	"crypto/rand"
	"fmt"
	"path/filepath"
	"strings"
	"time"

	"github.com/hubloo/hubloo/internal/config"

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
	// ProjectsDir is the projects folder of Claude Code, where it keeps a conversation per session;
	// empty never looks there.
	ProjectsDir string
}

// DefaultExitWait is how long a runner that closed its output is given to exit.
const DefaultExitWait = 5 * time.Second

type claudeCode struct {
	launcher Launcher
	tools    agenttools.Registry
	options  Options
}

// NewExecutor returns the executor of Claude Code on runners started by launcher, whose agents may
// call the tools of registry and run the claude checker finds, whose conversations live in the
// projects folder of cfg.
func NewExecutor(launcher Launcher, registry agenttools.Registry, checker compat.Checker, cfg config.Config) executor.Executor {
	return NewExecutorWithOptions(launcher, registry, Options{Checker: checker, ProjectsDir: cfg.ClaudeProjectsDir})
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

// session returns the session the agent resumes and the identifier a new one takes. A new session
// whose conversation already exists, as when its agent started it but the service never heard of it,
// is resumed: Claude Code refuses to start a session again under an identifier in use.
func (c *claudeCode) session(spec executor.Spec) (resume, newID string) {
	if spec.Resume != "" || spec.AgentSessionID == "" {
		return spec.Resume, ""
	}
	if c.hasConversation(spec.AgentSessionID) {
		return spec.AgentSessionID, ""
	}
	return "", spec.AgentSessionID
}

// hasConversation tells whether Claude Code keeps a conversation of the session sessionID, in the
// folder of any working directory.
func (c *claudeCode) hasConversation(sessionID string) bool {
	if c.options.ProjectsDir == "" {
		return false
	}
	found, err := filepath.Glob(filepath.Join(c.options.ProjectsDir, "*", sessionID+".jsonl"))
	return err == nil && len(found) > 0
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
	resume, newID := c.session(spec)
	return &runnerv1.Start{
		Cwd:                spec.Cwd,
		Resume:             resume,
		SessionId:          newID,
		Model:              settings.GetModel(),
		Effort:             settings.GetEffort(),
		PermissionMode:     settings.GetPermissionMode(),
		Env:                settings.GetEnv(),
		SystemPromptAppend: prompt,
		ClaudeSettingsJson: settings.GetClaudeSettingsJson(),
		Tools:              tools,
	}, nil
}
