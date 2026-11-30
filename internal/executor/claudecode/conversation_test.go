package claudecode_test

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/executor"
	"github.com/hubloo/hubloo/internal/executor/claudecode"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
)

const conversationID = "9d3c2b1a-4e5f-4a6b-8c7d-1e2f3a4b5c6d"

// keepConversation writes a conversation as Claude Code keeps it, in the project folder of
// recordedIn, its first entry saying no folder.
func keepConversation(t *testing.T, projects, folder, recordedIn string) {
	t.Helper()
	require.NoError(t, os.MkdirAll(filepath.Join(projects, folder), 0o700))
	lines := `{"type":"summary","summary":"Earlier"}` + "\n" +
		`{"type":"user","cwd":"` + recordedIn + `","message":{"role":"user","content":"hi"}}` + "\n"
	require.NoError(t, os.WriteFile(filepath.Join(projects, folder, conversationID+".jsonl"), []byte(lines), 0o600))
}

// resumeIn starts the agent of a session working in cwd, resuming the conversation, and returns
// the folder its runner was started in.
func resumeIn(t *testing.T, projects, cwd string) (string, error) {
	t.Helper()
	l := &launcher{process: newProcess()}
	exec := claudecode.NewExecutor(l, newTools(t), found, config.Config{ClaudeProjectsDir: projects})
	run, err := exec.Start(t.Context(), executor.Spec{Cwd: cwd, Resume: conversationID})
	if err != nil {
		return "", err
	}
	require.NoError(t, run.Stop(t.Context()))
	return l.start.GetCwd(), nil
}

func TestAConversationRecordedUnderTmpIsResumedThere(t *testing.T) {
	// A short folder of /tmp, which is /private/tmp on macOS: the session keeps it resolved.
	recorded, err := os.MkdirTemp("/tmp", "conv")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(recorded) })
	projects := t.TempDir()
	keepConversation(t, projects, "-tmp-"+filepath.Base(recorded), recorded)

	cwd, err := resumeIn(t, projects, session.ResolveFolder(recorded))

	require.NoError(t, err)
	assert.Equal(t, recorded, cwd, "Claude Code finds the conversation in the project folder of the folder it was recorded in")
}

func TestAConversationRecordedThroughALinkIsResumedThroughIt(t *testing.T) {
	base := t.TempDir()
	real := filepath.Join(base, "real")
	require.NoError(t, os.Mkdir(real, 0o700))
	link := filepath.Join(base, "link")
	require.NoError(t, os.Symlink(real, link))
	projects := t.TempDir()
	keepConversation(t, projects, claudecode.ProjectFolder(link), link)

	cwd, err := resumeIn(t, projects, session.ResolveFolder(link))

	require.NoError(t, err)
	assert.Equal(t, link, cwd)
}

func TestAConversationInTheFolderOfTheSessionIsResumedThere(t *testing.T) {
	work := t.TempDir()
	projects := t.TempDir()
	keepConversation(t, projects, claudecode.ProjectFolder(work), "/elsewhere")

	cwd, err := resumeIn(t, projects, work)

	require.NoError(t, err)
	assert.Equal(t, work, cwd)
}

func TestAConversationRecordedInAnotherFolderKeepsTheFolderOfTheSession(t *testing.T) {
	work := t.TempDir()
	projects := t.TempDir()
	keepConversation(t, projects, "-elsewhere", t.TempDir())
	require.NoError(t, os.MkdirAll(filepath.Join(projects, "-silent"), 0o700))

	cwd, err := resumeIn(t, projects, work)

	require.NoError(t, err)
	assert.Equal(t, work, cwd, "an agent never works in a folder the session does not show")
}

func TestAConversationFoundNowhereCannotBeResumed(t *testing.T) {
	l := &launcher{process: newProcess()}
	exec := claudecode.NewExecutor(l, newTools(t), found, config.Config{ClaudeProjectsDir: t.TempDir()})

	_, err := exec.Start(t.Context(), executor.Spec{Cwd: t.TempDir(), Resume: conversationID})

	require.ErrorIs(t, err, executor.ErrConversationNotFound)
	assert.Nil(t, l.start, "no runner starts")
}

func TestAConversationIsLookedForInTheConfigFolderTheSessionGives(t *testing.T) {
	work := t.TempDir()
	configDir := t.TempDir()
	keepConversation(t, filepath.Join(configDir, "projects"), claudecode.ProjectFolder(work), work)
	l := &launcher{process: newProcess()}
	exec := claudecode.NewExecutor(l, newTools(t), found, config.Config{ClaudeProjectsDir: t.TempDir()})

	run, err := exec.Start(t.Context(), executor.Spec{
		Cwd: work, Resume: conversationID,
		Settings: &hubloov1.SessionSettings{Env: map[string]string{"CLAUDE_CONFIG_DIR": configDir}},
	})

	require.NoError(t, err)
	require.NoError(t, run.Stop(t.Context()))
	assert.Equal(t, conversationID, l.start.GetResume())
}

func TestAProjectsFolderThatCannotBeReadLeavesTheAgentToResume(t *testing.T) {
	work := t.TempDir()

	cwd, err := resumeIn(t, filepath.Join(t.TempDir(), "missing"), work)

	require.NoError(t, err)
	assert.Equal(t, work, cwd)
}

func TestAConversationIdentifierThatIsAPathIsNeverLookedFor(t *testing.T) {
	for _, id := range []string{"", ".", "..", "../x", "a*b", `a\b`, "a[b]", "a?"} {
		assert.False(t, claudecode.ValidConversationID(id), id)
	}
	assert.True(t, claudecode.ValidConversationID(conversationID))
	l := &launcher{process: newProcess()}
	exec := claudecode.NewExecutor(l, newTools(t), found, config.Config{ClaudeProjectsDir: t.TempDir()})

	_, err := exec.Start(t.Context(), executor.Spec{Cwd: t.TempDir(), Resume: "../escape"})

	require.ErrorIs(t, err, executor.ErrConversationNotFound)
}

func TestTheProjectFolderReplacesAllButLettersAndDigits(t *testing.T) {
	assert.Equal(t, "-tmp-x", claudecode.ProjectFolder("/tmp/x"))
	assert.Equal(t, "-Users-me-my-app-v2", claudecode.ProjectFolder("/Users/me/my_app.v2"))
}
