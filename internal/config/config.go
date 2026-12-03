// Package config holds the configuration of the hubloo service, read from the environment.
package config

import (
	"fmt"
	"os"
	"path/filepath"
	"runtime"

	"github.com/hubloo/hubloo/pkg/kit/config"
)

// Config is the configuration of the service. Every field has a default: a fresh install needs no
// environment at all.
type Config struct {
	// DataDir holds everything the service keeps: its database, its key and its socket.
	DataDir string `env:"HUBLOO_DATA_DIR"`
	// LogLevel is one of debug, info, warn and error.
	LogLevel string `env:"LOG_LEVEL" envDefault:"info"`
	// LogPretty writes human-readable logs instead of JSON lines.
	LogPretty bool `env:"LOG_PRETTY"`
	// GitHubClientID is the public client identifier of the OAuth App the app logs in to with the
	// device flow. Without it, the app cannot offer the GitHub login.
	GitHubClientID string `env:"HUBLOO_GITHUB_CLIENT_ID"`
	// RunnerPath is the runner executable: a path, or a name looked up in PATH. Empty, the service
	// takes the hubloo-runner next to its own executable, then the one in PATH.
	RunnerPath string `env:"HUBLOO_RUNNER_PATH"`
	// ClaudeProjectsDir is the projects folder of the claudecode executor, one folder of
	// conversations per working directory; the history is imported and watched from there.
	// Empty, it is the projects folder of ClaudeConfigDir.
	ClaudeProjectsDir string `env:"HUBLOO_CLAUDE_PROJECTS_DIR"`
	// ClaudeConfigDir is the configuration folder of Claude Code the service runs with, as Claude
	// Code reads it; empty for ~/.claude.
	ClaudeConfigDir string `env:"CLAUDE_CONFIG_DIR"`
	// DebugRunner keeps the text the runners write on stderr, which may hold a prompt, in
	// RunnerStderrPath, a file readable by its owner alone; the logs only ever hold its size. A
	// switch for the developers of hubloo, never for a user.
	DebugRunner bool `env:"HUBLOO_DEBUG_RUNNER"`
	// Pprof serves the profiles of the service (net/http/pprof) on PprofSocketPath, a Unix socket
	// only its owner opens. A switch for the developers of hubloo, never for a user.
	Pprof bool `env:"HUBLOO_PPROF"`
	// NoConnectors keeps the connectors from their outside services, as GitHub for the pull requests
	// and the checks of a session: no connector serves any repository, and nothing is asked of those
	// services. The scratch service of the visual checks of the developers runs so, on a copy of the
	// data of a user, without spending their rate limit.
	NoConnectors bool `env:"HUBLOO_NO_CONNECTORS"`
	// HomeDir is the home directory of the user the service runs as, which Load fills; empty when
	// it cannot be found and nothing else needed it.
	HomeDir string
	// UserShell is the login shell of the user record, which Load fills: the agents run with the
	// environment it gives a terminal. Empty, they run with the environment of the service, the
	// usual folders of tools added to its PATH.
	UserShell string
}

// SocketPath is the Unix socket the service listens on, inside the data directory.
func (c Config) SocketPath() string {
	return filepath.Join(c.DataDir, "hubloo.sock")
}

// LockPath is the file the service keeps locked while it holds the data directory, inside it.
func (c Config) LockPath() string {
	return filepath.Join(c.DataDir, "hubloo.lock")
}

// KeyPath is the file holding the key of the service, inside the data directory.
func (c Config) KeyPath() string {
	return filepath.Join(c.DataDir, "key")
}

// SigningKeyPath is the file holding the signing key of the service, which proves it to the apps,
// inside the data directory.
func (c Config) SigningKeyPath() string {
	return filepath.Join(c.DataDir, "signing-key.pem")
}

// SealingKeyPath is the file holding the sealing key of the service, which opens the secrets the
// apps seal for it, inside the data directory.
func (c Config) SealingKeyPath() string {
	return filepath.Join(c.DataDir, "sealing-key.pem")
}

// RunnerStderrPath is the developer file holding the stderr of the runners when DebugRunner is
// on, inside the data directory.
func (c Config) RunnerStderrPath() string {
	return filepath.Join(c.DataDir, "runner-stderr.log")
}

// PprofSocketPath is the Unix socket serving the profiles of the service when Pprof is on, inside
// the data directory.
func (c Config) PprofSocketPath() string {
	return filepath.Join(c.DataDir, "pprof.sock")
}

// DatabasePath is the database of the service, inside the data directory.
func (c Config) DatabasePath() string {
	return filepath.Join(c.DataDir, "hubloo.db")
}

// Load reads the configuration from the environment, fills the data directory of the platform
// when none is given, and reads the login shell of the user record.
func Load() (Config, error) {
	cfg, err := config.Load[Config]()
	if err != nil {
		return cfg, fmt.Errorf("load the hubloo configuration: %w", err)
	}
	cfg.UserShell = userShell()
	if cfg.ClaudeProjectsDir == "" && cfg.ClaudeConfigDir != "" {
		cfg.ClaudeProjectsDir = filepath.Join(cfg.ClaudeConfigDir, "projects")
	}
	home, err := os.UserHomeDir()
	if err == nil {
		cfg.HomeDir = home
	}
	if cfg.DataDir != "" && cfg.ClaudeProjectsDir != "" {
		return cfg, nil
	}
	if err != nil {
		return cfg, fmt.Errorf("find the home directory: %w", err)
	}
	if cfg.DataDir == "" {
		cfg.DataDir = DefaultDataDir(runtime.GOOS, home)
	}
	if cfg.ClaudeProjectsDir == "" {
		cfg.ClaudeProjectsDir = DefaultClaudeProjectsDir(home)
	}
	return cfg, nil
}

// DefaultClaudeProjectsDir is where the claudecode executor keeps its conversations, under the
// home directory.
func DefaultClaudeProjectsDir(home string) string {
	return filepath.Join(home, ".claude", "projects")
}

// DefaultDataDir is where the service keeps its data on a platform, under the home directory.
func DefaultDataDir(goos, home string) string {
	if goos == "darwin" {
		return filepath.Join(home, "Library", "Application Support", "Hubloo")
	}
	return filepath.Join(home, ".local", "share", "hubloo")
}
