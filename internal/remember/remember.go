// Package remember knows Remember (github.com/hubloo/remember), the server memory of coding agents:
// the remember of the machine, found like Colony, which each user of the machine joins to their
// own server, in a home of their own, and which the service runs for that user alone
// (docs/remember.md). It is a tool of the machine whose row is the asking user's.
package remember

import (
	"context"
	"errors"
	"sync"
	"time"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/tool"
	"github.com/hubloo/hubloo/internal/userenv"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// Name is the name of Remember among the tools.
const Name = "remember"

// Title is the name of Remember as people read it.
const Title = "Remember"

// HomeVariable names, in the environment of remember and of the agents it serves, the home of the
// user it runs for: unset for the default user, whose remember keeps its own home.
const HomeVariable = "REMEMBER_HOME"

// ErrNotFound is returned when remember is neither in the PATH of the agents nor where go install
// puts it.
var ErrNotFound = errors.New("REMEMBER_NOT_FOUND")

// Status is what remember status --json tells of the home of one user. Its local status, with
// --local, tells only what the home holds: whether the server answers, its version and API, and the
// credentials it uses are left empty, and its problem is never UNREACHABLE.
type Status struct {
	// Version is the version of the remember that answered.
	Version string `json:"version"`
	// Paired tells whether the home holds a pairing with a server: the user joined Remember on
	// this machine.
	Paired bool `json:"paired"`
	// Server is the address of the server of the pairing.
	Server string `json:"server"`
	// Person is the name the server knows the user by.
	Person string `json:"person"`
	// Machine is the name the server knows this machine by.
	Machine string `json:"machine"`
	// Answers tells whether the server answered within the deadline of remember status.
	Answers bool `json:"answers"`
	// ServerVersion is the version of the server, when it answered.
	ServerVersion string `json:"server_version"`
	// API is the version of the API of the server this remember speaks.
	API string `json:"api"`
	// Queued counts what the hooks of the agents have not sent the server yet.
	Queued int `json:"queued"`
	// Credentials tell, per type of agent, whose credentials the server uses for the work of the
	// user: own, or server; absent when unknown.
	Credentials map[string]string `json:"credentials"`
	// Problem is the stable code of what keeps Remember from serving the user, one of the Problem
	// constants or a later one; empty when nothing does.
	Problem string `json:"problem"`
}

// The problems remember status tells.
const (
	// ProblemNotPaired: the home holds no pairing.
	ProblemNotPaired = "NOT_PAIRED"
	// ProblemUnreachable: the server does not answer within the deadline.
	ProblemUnreachable = "UNREACHABLE"
	// ProblemIncompatible: the server serves no version of the API this remember speaks.
	ProblemIncompatible = "INCOMPATIBLE"
	// ProblemCredentialsRefused: the provider refused the credentials the user gave the server,
	// whose work for the user waits.
	ProblemCredentialsRefused = "CREDENTIALS_REFUSED"
)

// Joined tells whether the user of the home joined a server of Remember on this machine.
func (s Status) Joined() bool {
	return s.Paired && s.Problem != ProblemNotPaired
}

// Home is where the remember of one user keeps its client on this machine: its pairing, its key,
// what waits for its server.
type Home struct {
	// Dir is the folder HomeVariable names; empty for the default user, whose remember keeps the
	// home a remember join run from a shell fills, ~/.remember.
	Dir string
}

// Env returns the variables that point remember, and the agents it serves, at the home: HomeVariable,
// or nothing for the home of the default user.
func (h Home) Env() map[string]string {
	if h.Dir == "" {
		return map[string]string{}
	}
	return map[string]string{HomeVariable: h.Dir}
}

// Command is a run of remember for one user.
type Command struct {
	// Args are the arguments of remember, such as status --json.
	Args []string
	// Stdin is what remember reads on its input: a code or a key, which never goes on a command
	// line, where any process of the machine reads it.
	Stdin []byte
	// Env are variables set over the environment of the agents for this run, such as the folder of
	// the settings of Claude Code of a session; the home of the user goes over them.
	Env map[string]string
}

// CLI is the remember of the machine, run for one user at a time in the home of that user, with
// the environment of the agents. It is a tool of the machine, per user: each user joins it to
// their own server.
type CLI interface {
	tool.Joiner
	// Find returns the remember of the machine, its links resolved: the first of the PATH of the
	// agents, then of where go install puts it; false when there is none.
	Find(ctx context.Context) (string, bool)
	// FindNow is Find in the environment of the agents known now, which it never waits for the
	// login shell of the user to resolve: the start of a session asks it.
	FindNow(ctx context.Context) (string, bool)
	// Home returns the home of userID on this machine, made private to the account of the service
	// for a user other than the default one.
	Home(ctx context.Context, userID string) (Home, error)
	// Run runs remember for userID, in its home, and returns what it printed on stdout:
	// ErrNotFound when there is none, a *RunError when it fails.
	Run(ctx context.Context, userID string, cmd Command) ([]byte, error)
	// StatusOf returns what remember status --json tells for userID, which asks their server. It,
	// LocalStatusOf and Plug run the remember at path, one Find or FindNow found, in the environment
	// of the agents known now: what it tells is that remember's.
	StatusOf(ctx context.Context, path, userID string) (Status, error)
	// LocalStatusOf returns what remember status --json --local tells for userID from their home
	// alone, never asking their server; ErrNoLocalStatus when remember knows no --local.
	LocalStatusOf(ctx context.Context, path, userID string) (Status, error)
	// Plug returns what remember plug claude-code --json tells to plug into a session of Claude
	// Code of userID whose settings are in claudeConfigDir, the CLAUDE_CONFIG_DIR of the session;
	// empty for the one of the environment of the agents.
	Plug(ctx context.Context, path, userID, claudeConfigDir string) (Plug, error)
	// SetCredentials gives the server of userID the credentials of Claude Code it works for them
	// with, the key on the input of remember, and tells whether the server holds other ones since.
	SetCredentials(ctx context.Context, userID string, creds Credentials) (bool, error)
	// RemoveCredentials takes the credentials of Claude Code of userID back from their server.
	RemoveCredentials(ctx context.Context, userID string) error
}

// Options tune the CLI; a zero field takes its default.
type Options struct {
	// StatusTimeout bounds a run of remember status; DefaultStatusTimeout by default.
	StatusTimeout time.Duration
	// LocalStatusTimeout bounds a run of remember status --local; DefaultLocalStatusTimeout by
	// default.
	LocalStatusTimeout time.Duration
	// JoinTimeout bounds a run of remember join; DefaultJoinTimeout by default.
	JoinTimeout time.Duration
	// PlugTimeout bounds a run of remember plug; DefaultPlugTimeout by default.
	PlugTimeout time.Duration
}

type cli struct {
	sys         system.System
	env         userenv.Environment
	home        string
	dataDir     string
	defaultUser identity.DefaultUserID
	machines    machine.MachineService
	log         zerolog.Logger
	options     Options

	// shell runs remember for the user of the shell alone, the default user, as hubloo doctor does.
	shell bool

	// mu guards defaultID and joins.
	mu sync.Mutex
	// defaultID is the default user once found: it never changes.
	defaultID string
	// joins hold one join at a time per user, by user: two joins in one home would race for its
	// pairing.
	joins map[string]chan struct{}
}

// New returns the remember found in the PATH of env, or where go install puts it, run for the
// users of the machine: the default user, defaultUser, in the home of a shell, any other in a home
// of its own in the data directory of cfg. A join names the machine as machines does; nil lets
// remember name it.
func New(
	sys system.System, env userenv.Environment, cfg config.Config, defaultUser identity.DefaultUserID,
	machines machine.MachineService, log zerolog.Logger,
) CLI {
	return NewWithOptions(sys, env, cfg, defaultUser, machines, log, Options{})
}

// NewWithOptions is New tuned by opts.
func NewWithOptions(
	sys system.System, env userenv.Environment, cfg config.Config, defaultUser identity.DefaultUserID,
	machines machine.MachineService, log zerolog.Logger, opts Options,
) CLI {
	if opts.StatusTimeout <= 0 {
		opts.StatusTimeout = DefaultStatusTimeout
	}
	if opts.LocalStatusTimeout <= 0 {
		opts.LocalStatusTimeout = DefaultLocalStatusTimeout
	}
	if opts.JoinTimeout <= 0 {
		opts.JoinTimeout = DefaultJoinTimeout
	}
	if opts.PlugTimeout <= 0 {
		opts.PlugTimeout = DefaultPlugTimeout
	}
	return &cli{
		sys: sys, env: env, home: cfg.HomeDir, dataDir: cfg.DataDir, defaultUser: defaultUser, machines: machines,
		log: log.With().Str("component", "remember").Logger(), options: opts, joins: map[string]chan struct{}{},
	}
}

// NewForShell returns the remember of the user of the shell it runs in, the default user of the
// Mac, in the home a shell gives it, whoever it is asked for, as hubloo doctor looks at it; it lets
// remember name the machine. A remember of the service answers a request that names no user with
// none of its homes.
func NewForShell(sys system.System, env userenv.Environment, cfg config.Config, log zerolog.Logger) CLI {
	c, _ := New(sys, env, cfg, nil, nil, log).(*cli)
	c.shell = true
	return c
}

// Name names Remember among the tools.
func (c *cli) Name() string { return Name }
