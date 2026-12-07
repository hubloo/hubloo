package remember_test

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/remember"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// patient lets a run of remember plug take its time: the first run of a fake just written waits for
// macOS to assess it, which takes seconds while other tests run.
var patient = remember.Options{PlugTimeout: time.Minute}

func TestPlugReadsWhatRememberTellsToPlugIntoASessionOfClaudeCode(t *testing.T) {
	t.Parallel()
	r := newRig(t, withOptions(patient))
	r.fake.answer(t, "plug", `{
		"present": false,
		"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "/go/bin/remember hook session-start"}]}]},
		"mcp_servers": {"remember": {"type": "stdio", "command": "/go/bin/remember", "args": ["mcp"]}},
		"env": {"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"},
		"min_claude_code": "2.1.118",
		"later": true
	}`, "", 0)

	plug, err := r.cli.Plug(t.Context(), r.fake.path(), "usr_ada", "")

	require.NoError(t, err)
	assert.False(t, plug.Present)
	assert.JSONEq(t, `{"SessionStart": [{"hooks": [{"type": "command", "command": "/go/bin/remember hook session-start"}]}]}`,
		string(plug.Hooks))
	assert.JSONEq(t, `{"remember": {"type": "stdio", "command": "/go/bin/remember", "args": ["mcp"]}}`, string(plug.MCPServers))
	assert.Equal(t, map[string]string{"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"}, plug.Env)
	assert.Equal(t, "2.1.118", plug.MinClaudeCode)
	assert.Equal(t, []string{"plug claude-code --json"}, r.fake.lines(t, "calls"))
	assert.Equal(t, []string{filepath.Join(r.dataDir, "remember", "usr_ada")}, r.fake.lines(t, "homes"),
		"remember runs in the home of the user")
}

func TestPlugTakesASetupPresentWithoutHooksNorServers(t *testing.T) {
	t.Parallel()
	r := newRig(t, withOptions(patient))
	r.fake.answer(t, "plug", `{"present": true, "hooks": null, "env": {"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"}}`, "", 0)

	plug, err := r.cli.Plug(t.Context(), r.fake.path(), defaultUser, "")

	require.NoError(t, err)
	assert.True(t, plug.Present)
	assert.Nil(t, plug.Hooks)
	assert.Nil(t, plug.MCPServers)
	assert.Equal(t, []string{"unset"}, r.fake.lines(t, "homes"), "the default user keeps the home of a shell")
}

func TestPlugReadsTheSettingsOfClaudeCodeWhereTheSessionKeepsThem(t *testing.T) {
	t.Parallel()
	f := newFake(t)
	// The remember of the fake, which also records the folder of the settings of Claude Code it is given.
	recording := strings.Replace(script, "/bin/cat > ", `printf '%s\n' "${CLAUDE_CONFIG_DIR-unset}" >> "$dir/configs"
/bin/cat > `, 1)
	require.NoError(t, os.WriteFile(f.path(), []byte(recording), 0o700)) //nolint:gosec // an executable
	f.answer(t, "plug", `{"present": true}`, "", 0)
	cli := remember.NewWithOptions(
		system.New(), environ{"PATH=" + f.dir, "CLAUDE_CONFIG_DIR=/agents/.claude"}, config.Config{DataDir: t.TempDir()},
		func(context.Context) (string, error) { return defaultUser, nil }, nil, zerolog.Nop(), patient,
	)

	_, err := cli.Plug(t.Context(), f.path(), "usr_ada", "/work/.claude-work")
	require.NoError(t, err)
	_, err = cli.Plug(t.Context(), f.path(), "usr_ada", "")
	require.NoError(t, err)

	assert.Equal(t, []string{"/work/.claude-work", "/agents/.claude"}, f.lines(t, "configs"),
		"the folder of the session, else the one of the agents")
}

func TestPlugRefusesWhatTheRunnerCouldNotLayIntoTheSettings(t *testing.T) {
	t.Parallel()
	r := newRig(t, withOptions(patient))
	for name, out := range map[string]string{
		"no plug":            "Usage: remember <command>\n",
		"hooks in a list":    `{"hooks": [{"type": "command"}]}`,
		"servers as text":    `{"mcp_servers": "remember"}`,
		"variables not text": `{"env": {"A": 1}}`,
	} {
		r.fake.answer(t, "plug", out, "", 0)

		_, err := r.cli.Plug(t.Context(), r.fake.path(), defaultUser, "")

		require.ErrorContains(t, err, "REMEMBER_NO_PLUG", name)
	}
}

func TestPlugFailsWithTheRunOfRemember(t *testing.T) {
	t.Parallel()
	r := newRig(t, withOptions(patient))
	r.fake.answer(t, "plug", "", "unknown command \"plug\"", 3)

	_, err := r.cli.Plug(t.Context(), r.fake.path(), defaultUser, "")

	var runErr *remember.RunError
	require.ErrorAs(t, err, &runErr)
	assert.Equal(t, 3, runErr.ExitCode)
}

func TestAPlugThatTakesTooLongIsGivenUp(t *testing.T) {
	t.Parallel()
	r := newRig(t, withOptions(remember.Options{PlugTimeout: 100 * time.Millisecond}))
	r.fake.sleep(t, "plug", 5)

	started := time.Now()
	_, err := r.cli.Plug(t.Context(), r.fake.path(), defaultUser, "")

	require.ErrorIs(t, err, context.DeadlineExceeded)
	assert.Less(t, time.Since(started), 4*time.Second)
}
