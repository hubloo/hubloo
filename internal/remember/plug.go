package remember

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"
)

// DefaultPlugTimeout bounds a run of remember plug, which reads files of the machine and never
// calls its server.
const DefaultPlugTimeout = 5 * time.Second

// errNoPlug is returned when remember plug exits 0 without printing a plug hubloo reads, as a
// remember older than the command does.
var errNoPlug = errors.New("REMEMBER_NO_PLUG")

// Plug is what remember plug claude-code --json tells a host to plug into one session of Claude
// Code, so that Remember runs in it without a file written: the commands name the remember that
// printed it, and find the home of the user in HomeVariable, which the session passes them.
type Plug struct {
	// Present tells that the user settings of Claude Code already hold the setup of Remember: the
	// host then adds neither Hooks nor MCPServers, which would run twice, only Env and the home.
	Present bool `json:"present"`
	// Hooks is the hooks object of a settings.json of Claude Code; nil for none.
	Hooks json.RawMessage `json:"hooks"`
	// MCPServers is an mcpServers map of Claude Code; nil for none.
	MCPServers json.RawMessage `json:"mcp_servers"`
	// Env are the variables the session gets, such as the one that turns off the memory Claude Code
	// keeps on its own, which Remember replaces.
	Env map[string]string `json:"env"`
	// MinClaudeCode is the oldest version of Claude Code the hooks run in; empty when any does.
	MinClaudeCode string `json:"min_claude_code"`
}

// ClaudeConfigVariable names the folder of the settings of Claude Code, which a session may move:
// remember plug reads the settings of the user there to tell whether they hold Remember.
const ClaudeConfigVariable = "CLAUDE_CONFIG_DIR"

// Plug runs remember plug claude-code --json for userID, within the PlugTimeout of the options, with
// the folder of the settings of Claude Code of the session when it has one of its own.
func (c *cli) Plug(ctx context.Context, path, userID, claudeConfigDir string) (Plug, error) {
	ctx, cancel := context.WithTimeout(ctx, c.options.PlugTimeout)
	defer cancel()
	cmd := Command{Args: []string{"plug", "claude-code", "--json"}}
	if claudeConfigDir != "" {
		cmd.Env = map[string]string{ClaudeConfigVariable: claudeConfigDir}
	}
	out, err := c.runAt(ctx, path, userID, cmd)
	if err != nil {
		return Plug{}, err
	}
	return parsePlug(out)
}

// parsePlug reads what remember plug printed: hooks and servers that are not JSON objects would
// keep the runner from starting the session, so a plug that holds them is refused whole.
func parsePlug(out []byte) (Plug, error) {
	var plug Plug
	if err := json.Unmarshal(out, &plug); err != nil {
		return Plug{}, fmt.Errorf("%w: remember plug printed no plug: %w", errNoPlug, err)
	}
	var ok bool
	if plug.Hooks, ok = object(plug.Hooks); !ok {
		return Plug{}, fmt.Errorf("%w: the hooks of the plug are not a JSON object", errNoPlug)
	}
	if plug.MCPServers, ok = object(plug.MCPServers); !ok {
		return Plug{}, fmt.Errorf("%w: the MCP servers of the plug are not a JSON object", errNoPlug)
	}
	return plug, nil
}

// object returns raw when it is a JSON object, nil when it is absent or null; false for anything
// else.
func object(raw json.RawMessage) (json.RawMessage, bool) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		return nil, true
	}
	var fields map[string]json.RawMessage
	if json.Unmarshal(trimmed, &fields) != nil {
		return nil, false
	}
	return trimmed, true
}
