package inspector

import (
	"encoding/json"
	"path/filepath"
	"strings"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// configDirVariable is the variable of the environment of the agent that names the folder of the
// configuration of Claude Code, and so the account it logs in from.
const configDirVariable = "CLAUDE_CONFIG_DIR"

// unsharedVariables are the variables that run the agent on something else than the login of a
// configuration folder: the API by a key, a token or another endpoint, another subscription by
// its token, which is a secret and so names no account. Such an agent has no limits to share.
var unsharedVariables = []string{
	"ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_OAUTH_TOKEN",
}

// cloudVariables are the switches that run the agent on the models of a cloud provider, without
// a subscription.
var cloudVariables = []string{"CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY"}

// Accounts names the account the agent of a session runs on, which its limits belong to.
type Accounts struct {
	home string
	// defaultDir is the configuration folder the service runs with, whose login is the default
	// account; empty when the home directory is unknown.
	defaultDir string
}

// NewAccounts returns the Accounts of a service run by a user whose home directory is home, with
// the configuration folder of Claude Code configDir, empty for ~/.claude.
func NewAccounts(home, configDir string) Accounts {
	a := Accounts{home: home}
	if configDir == "" && home != "" {
		configDir = filepath.Join(home, ".claude")
	}
	a.defaultDir, _ = a.absolute(configDir)
	return a
}

// Of names the account the agent of a session runs on, from its settings: the configuration
// folder of Claude Code, empty for the default one. subscribed is false for an agent that runs on
// anything else than the login of a configuration folder, by its environment or by the
// settings.json the user wrote: an API key, token or endpoint, a cloud provider, a key helper, or
// a subscription token, which is a secret and so names no account. It is false too for a folder
// given relative, which names no folder for sure.
func (a Accounts) Of(settings *hubloov1.SessionSettings) (account string, subscribed bool) {
	var written struct {
		Env          map[string]string `json:"env"`
		APIKeyHelper string            `json:"apiKeyHelper"`
	}
	if settings.GetClaudeSettingsJson() != "" {
		_ = json.Unmarshal([]byte(settings.GetClaudeSettingsJson()), &written)
	}
	envs := []map[string]string{settings.GetEnv(), written.Env}
	if strings.TrimSpace(written.APIKeyHelper) != "" {
		return "", false
	}
	for _, env := range envs {
		for _, name := range unsharedVariables {
			if env[name] != "" {
				return "", false
			}
		}
		for _, name := range cloudVariables {
			if on(env[name]) {
				return "", false
			}
		}
	}
	for _, env := range envs {
		if dir := env[configDirVariable]; dir != "" {
			return a.account(dir)
		}
	}
	return "", true
}

// account names the account of a configuration folder: empty for the default one.
func (a Accounts) account(dir string) (string, bool) {
	dir, ok := a.absolute(dir)
	if !ok {
		return "", false
	}
	if dir == a.defaultDir {
		return "", true
	}
	return dir, true
}

// absolute returns a folder as an absolute and clean path, ~ standing for the home directory;
// false for a folder relative, or under an unknown home.
func (a Accounts) absolute(dir string) (string, bool) {
	if dir == "~" || strings.HasPrefix(dir, "~/") {
		if a.home == "" {
			return "", false
		}
		dir = filepath.Join(a.home, strings.TrimPrefix(dir, "~"))
	}
	if !filepath.IsAbs(dir) {
		return "", false
	}
	return filepath.Clean(dir), true
}

// on tells whether a switch of the environment is on, as Claude Code reads it.
func on(value string) bool {
	switch strings.ToLower(strings.TrimSpace(value)) {
	case "", "0", "false", "no", "off":
		return false
	default:
		return true
	}
}
