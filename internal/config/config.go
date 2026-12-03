// Package config holds the configuration of the hubloo service, read from the environment.
package config

import (
	"errors"
	"fmt"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"

	"github.com/hubloo/hubloo/pkg/kit/config"
)

// Network is how the network listener of the service is reached (docs/remote.md).
type Network string

// The modes of the network listener.
const (
	// NetworkOff serves the Unix socket alone.
	NetworkOff Network = "off"
	// NetworkMTLS serves the network in mutual TLS on NetworkAddress.
	NetworkMTLS Network = "mtls"
	// NetworkCloudflare serves the network in plain HTTP on 127.0.0.1, at the port of
	// NetworkAddress, for cloudflared on the same machine.
	NetworkCloudflare Network = "cloudflare"
)

// ErrInvalid is returned when a setting holds a value the service does not take.
var ErrInvalid = errors.New("INVALID_CONFIGURATION")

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
	// Network is how the network listener is reached; off, the service serves its Unix socket
	// alone.
	Network Network `env:"HUBLOO_NETWORK" envDefault:"off"`
	// NetworkAddress is the address of the network listener, host:port; in cloudflare mode only its
	// port counts, on 127.0.0.1.
	NetworkAddress string `env:"HUBLOO_NETWORK_ADDRESS" envDefault:":7443"`
	// PublicURL is the address the apps reach the network listener at, written in the pairing
	// codes; without it, no code is made.
	PublicURL string `env:"HUBLOO_PUBLIC_URL"`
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

// NetworkOn tells whether the service serves a network listener; an empty mode is off.
func (c Config) NetworkOn() bool {
	return c.Network != "" && c.Network != NetworkOff
}

// NetworkPort is the port of NetworkAddress.
func (c Config) NetworkPort() (string, error) {
	return NetworkAddressPort(c.NetworkAddress)
}

// NetworkAddressPort is the port of address, a value of HUBLOO_NETWORK_ADDRESS: host:port or :port,
// the port a decimal number up to 65535. It is the one rule of that address, which hubloo install
// also applies to the address it writes there, so that it never writes one the service refuses.
func NetworkAddressPort(address string) (string, error) {
	_, port, err := net.SplitHostPort(address)
	if err != nil {
		return "", fmt.Errorf("%w: HUBLOO_NETWORK_ADDRESS %q is not host:port", ErrInvalid, address)
	}
	if n, err := strconv.ParseUint(port, 10, 16); err != nil || (n == 0 && port != "0") {
		return "", fmt.Errorf("%w: HUBLOO_NETWORK_ADDRESS %q has no valid port", ErrInvalid, address)
	}
	return port, nil
}

// Validate refuses a network mode the service does not know, and, with a network listener, an
// address without a port or a public address that is not an https URL.
func (c Config) Validate() error {
	switch c.Network {
	case "", NetworkOff:
		return nil
	case NetworkMTLS, NetworkCloudflare:
	default:
		return fmt.Errorf("%w: HUBLOO_NETWORK is %q, not off, mtls or cloudflare", ErrInvalid, c.Network)
	}
	if _, err := c.NetworkPort(); err != nil {
		return err
	}
	if c.PublicURL == "" {
		return nil
	}
	if u, err := url.Parse(c.PublicURL); err != nil || u.Scheme != "https" || u.Host == "" {
		return fmt.Errorf("%w: HUBLOO_PUBLIC_URL %q is not an https URL", ErrInvalid, c.PublicURL)
	}
	return nil
}

// Load reads the configuration from the environment, fills the data directory of the platform
// when none is given, reads the login shell of the user record, and refuses a configuration
// Validate refuses.
func Load() (Config, error) {
	cfg, err := config.Load[Config]()
	if err != nil {
		return cfg, fmt.Errorf("load the hubloo configuration: %w", err)
	}
	if err := cfg.Validate(); err != nil {
		return cfg, err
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
