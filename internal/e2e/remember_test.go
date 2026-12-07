package e2e_test

import (
	"bytes"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// rememberKey is the API key of a session whose user joined Remember.
const rememberKey = "sk-e2e-for-the-server-of-remember-0123456789"

func TestASessionOfAUserWhoJoinedRememberRunsWithItAndGivesItsCredentials(t *testing.T) {
	records := t.TempDir()
	t.Setenv(rememberRecords, records)
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()

	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: completeText, ClientMessageId: "88888888-8888-4888-8888-888888888888",
		Settings: &hubloov1.SessionSettings{PermissionMode: "default", Env: map[string]string{
			"ANTHROPIC_API_KEY": rememberKey, "ANTHROPIC_BASE_URL": "https://gateway.example.com",
			"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "0",
		}},
	}
	h.call(http.MethodPost, "/v1/sessions", create, &hubloov1.CreateSessionResponse{})

	environ(t, cwd, "1")
	start := starts(t, cwd)[0]
	assert.Equal(t, "1", start.GetEnv()["CLAUDE_CODE_DISABLE_AUTO_MEMORY"], "Remember keeps the memory instead")
	assert.NotContains(t, start.GetEnv(), "REMEMBER_HOME", "the default user keeps the home of a shell")
	assert.JSONEq(t, rememberHooks, start.GetPlug().GetHooksJson())
	assert.JSONEq(t, rememberServers, start.GetPlug().GetMcpServersJson())
	given := filepath.Join(records, "credentials")
	require.Eventually(t, func() bool {
		data, err := os.ReadFile(given)
		return err == nil && bytes.Contains(data, []byte("\n"))
	}, timeout, 10*time.Millisecond)
	data, err := os.ReadFile(given)
	require.NoError(t, err)
	assert.Equal(t, "credentials set claude-code --json --base-url https://gateway.example.com "+rememberKey+"\n", string(data),
		"the key of the session goes to the server of the user, on the input of remember")

	h.stop()
	assert.False(t, bytes.Contains(h.logs.Bytes(), []byte(rememberKey)), "the key was logged")
}

func TestASessionOfAUserWhoDidNotJoinRememberRunsAsWithoutIt(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()

	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: completeText, ClientMessageId: "99999999-9999-4999-8999-999999999999",
		Settings: &hubloov1.SessionSettings{PermissionMode: "default", Env: map[string]string{"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "0"}},
	}
	h.call(http.MethodPost, "/v1/sessions", create, &hubloov1.CreateSessionResponse{})

	environ(t, cwd, "1")
	start := starts(t, cwd)[0]
	assert.Equal(t, map[string]string{"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "0"}, start.GetEnv())
	assert.Nil(t, start.GetPlug())
}
