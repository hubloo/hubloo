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
	// GitHubClientID is the public client identifier of the GitHub App the app logs in to with the
	// device flow. Without it, the app cannot offer the GitHub login.
	GitHubClientID string `env:"HUBLOO_GITHUB_CLIENT_ID"`
	// RunnerPath is the runner executable: a path, or a name looked up in PATH. Empty, the service
	// takes the hubloo-runner next to its own executable, then the one in PATH.
	RunnerPath string `env:"HUBLOO_RUNNER_PATH"`
}

// SocketPath is the Unix socket the service listens on, inside the data directory.
func (c Config) SocketPath() string {
	return filepath.Join(c.DataDir, "hubloo.sock")
}

// KeyPath is the file holding the key of the service, inside the data directory.
func (c Config) KeyPath() string {
	return filepath.Join(c.DataDir, "key")
}

// DatabasePath is the database of the service, inside the data directory.
func (c Config) DatabasePath() string {
	return filepath.Join(c.DataDir, "hubloo.db")
}

// Load reads the configuration from the environment and fills the data directory of the platform
// when none is given.
func Load() (Config, error) {
	cfg, err := config.Load[Config]()
	if err != nil {
		return cfg, fmt.Errorf("load the hubloo configuration: %w", err)
	}
	if cfg.DataDir == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return cfg, fmt.Errorf("find the home directory: %w", err)
		}
		cfg.DataDir = DefaultDataDir(runtime.GOOS, home)
	}
	return cfg, nil
}

// DefaultDataDir is where the service keeps its data on a platform, under the home directory.
func DefaultDataDir(goos, home string) string {
	if goos == "darwin" {
		return filepath.Join(home, "Library", "Application Support", "Hubloo")
	}
	return filepath.Join(home, ".local", "share", "hubloo")
}
