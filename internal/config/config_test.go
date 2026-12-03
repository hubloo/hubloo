package config_test

import (
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/config"
)

func TestLoadUsesTheGivenDataDir(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("HUBLOO_DATA_DIR", dir)
	t.Setenv("HUBLOO_GITHUB_CLIENT_ID", "Ov23liClient")
	t.Setenv("HUBLOO_PPROF", "false")

	cfg, err := config.Load()

	require.NoError(t, err)
	assert.Equal(t, dir, cfg.DataDir)
	assert.Equal(t, "Ov23liClient", cfg.GitHubClientID)
	assert.Equal(t, filepath.Join(dir, "hubloo.sock"), cfg.SocketPath())
	assert.Equal(t, filepath.Join(dir, "key"), cfg.KeyPath())
	assert.Equal(t, filepath.Join(dir, "signing-key.pem"), cfg.SigningKeyPath())
	assert.Equal(t, filepath.Join(dir, "sealing-key.pem"), cfg.SealingKeyPath())
	assert.Equal(t, filepath.Join(dir, "hubloo.lock"), cfg.LockPath())
	assert.Equal(t, filepath.Join(dir, "hubloo.db"), cfg.DatabasePath())
	assert.Equal(t, filepath.Join(dir, "runner-stderr.log"), cfg.RunnerStderrPath())
	assert.Equal(t, filepath.Join(dir, "pprof.sock"), cfg.PprofSocketPath())
	assert.Equal(t, "info", cfg.LogLevel)
	assert.False(t, cfg.Pprof, "the profiles are off by default")
}

func TestLoadDefaultsTheDataDir(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", "")
	t.Setenv("CLAUDE_CONFIG_DIR", "")
	t.Setenv("HOME", "/home/someone")

	cfg, err := config.Load()

	require.NoError(t, err)
	assert.NotEmpty(t, cfg.DataDir)
	assert.Equal(t, "/home/someone/.claude/projects", cfg.ClaudeProjectsDir)
}

func TestLoadUsesTheGivenClaudeProjectsDir(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", "/data")
	t.Setenv("HUBLOO_CLAUDE_PROJECTS_DIR", "/elsewhere")

	cfg, err := config.Load()

	require.NoError(t, err)
	assert.Equal(t, "/elsewhere", cfg.ClaudeProjectsDir)
}

func TestLoadTakesTheProjectsOfTheConfigFolderOfClaudeCode(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", "/data")
	t.Setenv("HUBLOO_CLAUDE_PROJECTS_DIR", "")
	t.Setenv("CLAUDE_CONFIG_DIR", "/cc")

	cfg, err := config.Load()

	require.NoError(t, err)
	assert.Equal(t, "/cc/projects", cfg.ClaudeProjectsDir)
}

func TestLoadKeepsTheStderrOfTheRunnersOnlyWhenAsked(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", "/data")
	t.Setenv("HUBLOO_DEBUG_RUNNER", "")
	quiet, err := config.Load()
	require.NoError(t, err)
	t.Setenv("HUBLOO_DEBUG_RUNNER", "1")

	debug, err := config.Load()

	require.NoError(t, err)
	assert.False(t, quiet.DebugRunner)
	assert.True(t, debug.DebugRunner)
}

func TestLoadFailsWithoutAHomeDirectory(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", "")
	t.Setenv("HOME", "")

	_, err := config.Load()

	require.ErrorContains(t, err, "home directory")
}

func TestLoadRefusesAMalformedValue(t *testing.T) {
	t.Setenv("LOG_PRETTY", "maybe")

	_, err := config.Load()

	require.Error(t, err)
}

func TestDefaultDataDirPerPlatform(t *testing.T) {
	assert.Equal(t, "/Users/me/Library/Application Support/Hubloo", config.DefaultDataDir("darwin", "/Users/me"))
	assert.Equal(t, "/home/me/.local/share/hubloo", config.DefaultDataDir("linux", "/home/me"))
}

func TestLoadReadsTheRunnerPath(t *testing.T) {
	t.Setenv("HUBLOO_RUNNER_PATH", "/opt/hubloo/hubloo-runner")

	cfg, err := config.Load()

	require.NoError(t, err)
	assert.Equal(t, "/opt/hubloo/hubloo-runner", cfg.RunnerPath)
}

func TestLoadKeepsTheConnectorsOnUnlessTurnedOff(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", "/data")
	t.Setenv("HUBLOO_NO_CONNECTORS", "")
	on, err := config.Load()
	require.NoError(t, err)
	t.Setenv("HUBLOO_NO_CONNECTORS", "true")

	off, err := config.Load()

	require.NoError(t, err)
	assert.False(t, on.NoConnectors)
	assert.True(t, off.NoConnectors)
}

func TestLoadTurnsTheProfilesOn(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", t.TempDir())
	t.Setenv("HUBLOO_PPROF", "true")

	cfg, err := config.Load()

	require.NoError(t, err)
	assert.True(t, cfg.Pprof)
}

func TestLoadReadsTheLoginShellOfTheUserRecord(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", "/data")
	t.Setenv("SHELL", "/not/the/record")

	cfg, err := config.Load()

	require.NoError(t, err)
	assert.True(t, filepath.IsAbs(cfg.UserShell), "an absolute path: %q", cfg.UserShell)
	assert.NotEqual(t, "/not/the/record", cfg.UserShell, "the record, never the environment")
}

func TestShellOfRecordTakesTheLastFieldOfTheEntry(t *testing.T) {
	assert.Equal(t, "/bin/zsh", config.ShellOfRecord("me:********:501:20::0:0:Me:/Users/me:/bin/zsh\n"))
	assert.Equal(t, "/usr/bin/fish", config.ShellOfRecord("me:x:1000:1000:Me,,,:/home/me:/usr/bin/fish\n"))
	assert.Empty(t, config.ShellOfRecord("me:x:1000:1000:Me:/home/me:\n"), "no shell")
	assert.Empty(t, config.ShellOfRecord("me:x:1000:1000:Me:/home/me:zsh"), "not an absolute path")
	assert.Empty(t, config.ShellOfRecord("garbage"))
	assert.Empty(t, config.ShellOfRecord(""))
}

func TestLoadLeavesTheNetworkOffByDefault(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", "/data")
	t.Setenv("HUBLOO_NETWORK", "")
	t.Setenv("HUBLOO_NETWORK_ADDRESS", "")
	t.Setenv("HUBLOO_PUBLIC_URL", "")

	cfg, err := config.Load()

	require.NoError(t, err)
	assert.Equal(t, config.NetworkOff, cfg.Network)
	assert.False(t, cfg.NetworkOn())
	assert.Equal(t, ":7443", cfg.NetworkAddress)
	assert.Empty(t, cfg.PublicURL)
}

func TestLoadReadsTheNetwork(t *testing.T) {
	for _, mode := range []config.Network{config.NetworkMTLS, config.NetworkCloudflare} {
		t.Setenv("HUBLOO_DATA_DIR", "/data")
		t.Setenv("HUBLOO_NETWORK", string(mode))
		t.Setenv("HUBLOO_NETWORK_ADDRESS", "100.96.140.41:8443")
		t.Setenv("HUBLOO_PUBLIC_URL", "https://100.96.140.41:8443")

		cfg, err := config.Load()

		require.NoError(t, err)
		assert.Equal(t, mode, cfg.Network)
		assert.True(t, cfg.NetworkOn())
		assert.Equal(t, "100.96.140.41:8443", cfg.NetworkAddress)
		assert.Equal(t, "https://100.96.140.41:8443", cfg.PublicURL)
		port, err := cfg.NetworkPort()
		require.NoError(t, err)
		assert.Equal(t, "8443", port)
	}
}

func TestLoadRefusesAnUnknownNetwork(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", "/data")
	t.Setenv("HUBLOO_NETWORK", "tailscale")

	_, err := config.Load()

	require.ErrorIs(t, err, config.ErrInvalid)
	require.ErrorContains(t, err, "HUBLOO_NETWORK")
}

func TestValidateRefusesABadNetworkAddressOrPublicURL(t *testing.T) {
	for _, cfg := range []config.Config{
		{Network: config.NetworkMTLS, NetworkAddress: "7443"},
		{Network: config.NetworkMTLS, NetworkAddress: ":port"},
		{Network: config.NetworkCloudflare, NetworkAddress: ":70000"},
		{Network: config.NetworkMTLS, NetworkAddress: ":7443", PublicURL: "http://100.96.140.41:7443"},
		{Network: config.NetworkMTLS, NetworkAddress: ":7443", PublicURL: "https://"},
		{Network: config.NetworkMTLS, NetworkAddress: ":7443", PublicURL: "https://bad host"},
	} {
		require.ErrorIs(t, cfg.Validate(), config.ErrInvalid, cfg)
	}
}

func TestNetworkAddressPortTakesADecimalPortUpTo65535(t *testing.T) {
	for address, want := range map[string]string{
		":7443": "7443", "100.96.140.41:8443": "8443", "[::1]:7443": "7443", "127.0.0.1:0": "0", ":65535": "65535",
	} {
		port, err := config.NetworkAddressPort(address)

		require.NoError(t, err, address)
		assert.Equal(t, want, port, address)
	}
	for _, address := range []string{"7443", "100.96.140.41", ":", ":abc", ":-1", ":+80", ":65536", ":00"} {
		_, err := config.NetworkAddressPort(address)

		require.ErrorIs(t, err, config.ErrInvalid, address)
		require.ErrorContains(t, err, "HUBLOO_NETWORK_ADDRESS", address)
	}
}

func TestValidateTakesAnyAddressWhileTheNetworkIsOff(t *testing.T) {
	for _, cfg := range []config.Config{
		{},
		{Network: config.NetworkOff, NetworkAddress: "nonsense", PublicURL: "nonsense"},
		{Network: config.NetworkMTLS, NetworkAddress: "127.0.0.1:0"},
	} {
		require.NoError(t, cfg.Validate(), cfg)
	}
}
