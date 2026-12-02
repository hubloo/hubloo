package e2e_test

import (
	"bytes"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/userenv"
)

// environ reads the environment the runner of the n-th start in cwd ran with.
func environ(t *testing.T, cwd string, n string) map[string]string {
	t.Helper()
	path := filepath.Join(cwd, "environ-"+n)
	require.Eventually(t, func() bool {
		_, err := os.Stat(path)
		return err == nil
	}, timeout, 10*time.Millisecond, "the runner started")
	data, err := os.ReadFile(path)
	require.NoError(t, err)
	vars := map[string]string{}
	for entry := range strings.SplitSeq(string(data), "\x00") {
		if key, value, ok := strings.Cut(entry, "="); ok {
			vars[key] = value
		}
	}
	return vars
}

func TestTheAgentRunsInTheEnvironmentOfTheLoginShellOfTheUser(t *testing.T) {
	h := newHarness(t)
	h.cfg.UserShell = filepath.Join(fakeBin, "zsh")
	h.cfg.HomeDir = t.TempDir()
	cwd := t.TempDir()
	h.start()
	live, _ := h.dial()
	live.subscribe(0)

	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: completeText, ClientMessageId: "77777777-7777-4777-8777-777777777777",
		Settings: &hubloov1.SessionSettings{PermissionMode: "default", Env: map[string]string{shellOverride: "session"}},
	}
	h.call(http.MethodPost, "/v1/sessions", create, &hubloov1.CreateSessionResponse{})

	ran := environ(t, cwd, "1")
	assert.True(t, strings.HasPrefix(ran["PATH"], shellBin+":"), "the PATH of the login shell: %q", ran["PATH"])
	assert.Contains(t, ran["PATH"], fakeBin, "the PATH of the service follows")
	assert.Equal(t, "yes", ran["E2E_FROM_SHELL"])
	assert.NotEqual(t, shellAPIKey, ran["ANTHROPIC_API_KEY"], "the shell has no say over the variables of Claude Code")
	assert.NotContains(t, ran, userenv.ResolvingVariable)
	// The variables of the session travel in Start, which the runner sets over its environment.
	assert.Equal(t, "shell", ran[shellOverride])
	assert.Equal(t, "session", starts(t, cwd)[0].GetEnv()[shellOverride])

	h.stop()
	assert.Contains(t, string(h.logs.Bytes()), "resolved the environment of the login shell")
	assert.False(t, bytes.Contains(h.logs.Bytes(), []byte(shellAPIKey)), "a value of the shell was logged")
	assert.False(t, bytes.Contains(h.logs.Bytes(), []byte(shellBin)), "a value of the shell was logged")
}
