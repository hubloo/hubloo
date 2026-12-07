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
	exec := claudecode.NewExecutor(l, newTools(t), found, config.Config{ClaudeProjectsDir: projects}, nil)
	run, err := exec.Start(t.Context(), executor.Spec{Cwd: cwd, Resume: conversationID})
	if err != nil {
		return "", err
	}
	require.NoError(t, run.Stop(t.Context()))
	return l.start.GetCwd(), nil
}

// resolved returns a new temporary folder resolved through its symbolic links, as a session keeps
// its folder.
func resolved(t *testing.T) string {
	t.Helper()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	return dir
}

// assertLinked checks that the project folder of cwd links to the conversation kept in folder, and
// that the original is still the file it was.
func assertLinked(t *testing.T, projects, folder, cwd string) {
	t.Helper()
	original := filepath.Join(projects, folder, conversationID+".jsonl")
	target, err := os.Readlink(filepath.Join(projects, claudecode.ProjectFolder(cwd), conversationID+".jsonl"))
	require.NoError(t, err)
	assert.Equal(t, original, target)
	info, err := os.Lstat(original)
	require.NoError(t, err)
	assert.True(t, info.Mode().IsRegular(), "the original stays where it was")
}

func TestAConversationRecordedUnderALinkedParentIsLinkedWhereClaudeCodeLooks(t *testing.T) {
	// A folder under a parent that is a link, as /tmp is to /private/tmp on macOS: Claude Code
	// resolves it and looks in -private-tmp-…, while the conversation was kept in -tmp-….
	base := resolved(t)
	parent := filepath.Join(base, "private")
	require.NoError(t, os.Mkdir(parent, 0o700))
	link := filepath.Join(base, "tmp")
	require.NoError(t, os.Symlink(parent, link))
	recorded := filepath.Join(link, "conv")
	require.NoError(t, os.Mkdir(recorded, 0o700))
	projects := t.TempDir()
	folder := claudecode.ProjectFolder(recorded)
	keepConversation(t, projects, folder, recorded)
	agents := filepath.Join(projects, folder, conversationID, "subagents")
	require.NoError(t, os.MkdirAll(agents, 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(agents, "agent-a1.jsonl"), []byte("{}\n"), 0o600))
	before, err := os.ReadFile(filepath.Join(projects, folder, conversationID+".jsonl"))
	require.NoError(t, err)
	cwd := session.ResolveFolder(recorded)

	started, err := resumeIn(t, projects, cwd)

	require.NoError(t, err)
	assert.Equal(t, cwd, started, "Claude Code resumes from the resolved folder")
	assert.NotEqual(t, folder, claudecode.ProjectFolder(cwd))
	assertLinked(t, projects, folder, cwd)
	agentsLink, err := os.Readlink(filepath.Join(projects, claudecode.ProjectFolder(cwd), conversationID))
	require.NoError(t, err)
	assert.Equal(t, filepath.Join(projects, folder, conversationID), agentsLink)
	after, err := os.ReadFile(filepath.Join(projects, folder, conversationID+".jsonl"))
	require.NoError(t, err)
	assert.Equal(t, before, after, "the original is never changed")

	again, err := resumeIn(t, projects, cwd)

	require.NoError(t, err)
	assert.Equal(t, cwd, again, "a conversation linked already is resumed through its link")
	assertLinked(t, projects, folder, cwd)
}

func TestAConversationRecordedThroughALinkIsLinkedIntoTheResolvedFolder(t *testing.T) {
	base := resolved(t)
	real := filepath.Join(base, "real")
	require.NoError(t, os.Mkdir(real, 0o700))
	link := filepath.Join(base, "link")
	require.NoError(t, os.Symlink(real, link))
	projects := t.TempDir()
	keepConversation(t, projects, claudecode.ProjectFolder(link), link)

	cwd, err := resumeIn(t, projects, real)

	require.NoError(t, err)
	assert.Equal(t, real, cwd)
	assertLinked(t, projects, claudecode.ProjectFolder(link), real)
}

func TestALinkThatNoLongerLeadsToTheConversationIsReplaced(t *testing.T) {
	for kind, stale := range map[string]func(projects string) string{
		"dangling": func(projects string) string { return filepath.Join(projects, "-gone", conversationID+".jsonl") },
		"elsewhere": func(projects string) string {
			other := filepath.Join(projects, "-other", "copy.jsonl")
			require.NoError(t, os.MkdirAll(filepath.Dir(other), 0o700))
			require.NoError(t, os.WriteFile(other, []byte("{}\n"), 0o600))
			return other
		},
	} {
		work := resolved(t)
		projects := t.TempDir()
		keepConversation(t, projects, "-elsewhere", work)
		name := filepath.Join(projects, claudecode.ProjectFolder(work), conversationID+".jsonl")
		require.NoError(t, os.MkdirAll(filepath.Dir(name), 0o700))
		require.NoError(t, os.Symlink(stale(projects), name))

		cwd, err := resumeIn(t, projects, work)

		require.NoError(t, err, kind)
		assert.Equal(t, work, cwd, kind)
		assertLinked(t, projects, "-elsewhere", work)
	}
}

func TestAFileInTheProjectFolderIsNeverReplaced(t *testing.T) {
	work := resolved(t)
	projects := t.TempDir()
	keepConversation(t, projects, "-elsewhere", work)
	agents := filepath.Join(projects, "-elsewhere", conversationID)
	require.NoError(t, os.Mkdir(agents, 0o700))
	taken := filepath.Join(projects, claudecode.ProjectFolder(work), conversationID)
	require.NoError(t, os.MkdirAll(taken, 0o700))

	_, err := resumeIn(t, projects, work)

	require.NoError(t, err)
	info, err := os.Lstat(taken)
	require.NoError(t, err)
	assert.True(t, info.IsDir(), "a folder there is left alone")
	assertLinked(t, projects, "-elsewhere", work)
}

func TestAConversationInTheFolderOfTheSessionIsResumedThere(t *testing.T) {
	work := resolved(t)
	projects := t.TempDir()
	keepConversation(t, projects, claudecode.ProjectFolder(work), "/elsewhere")

	cwd, err := resumeIn(t, projects, work)

	require.NoError(t, err)
	assert.Equal(t, work, cwd)
	entries, err := os.ReadDir(filepath.Join(projects, claudecode.ProjectFolder(work)))
	require.NoError(t, err)
	assert.Len(t, entries, 1, "nothing is linked")
}

func TestAConversationRecordedInAnotherFolderIsResumedInTheFolderOfTheSession(t *testing.T) {
	work := resolved(t)
	projects := t.TempDir()
	keepConversation(t, projects, "-elsewhere", t.TempDir())
	require.NoError(t, os.MkdirAll(filepath.Join(projects, "-silent"), 0o700))

	cwd, err := resumeIn(t, projects, work)

	require.NoError(t, err)
	assert.Equal(t, work, cwd, "an agent never works in a folder the session does not show")
	assertLinked(t, projects, "-elsewhere", work)
}

func TestAConversationFoundNowhereCannotBeResumed(t *testing.T) {
	l := &launcher{process: newProcess()}
	exec := claudecode.NewExecutor(l, newTools(t), found, config.Config{ClaudeProjectsDir: t.TempDir()}, nil)

	_, err := exec.Start(t.Context(), executor.Spec{Cwd: t.TempDir(), Resume: conversationID})

	require.ErrorIs(t, err, executor.ErrConversationNotFound)
	assert.Nil(t, l.start, "no runner starts")
}

func TestAConversationIsLookedForInTheConfigFolderTheSessionGives(t *testing.T) {
	work := t.TempDir()
	configDir := t.TempDir()
	keepConversation(t, filepath.Join(configDir, "projects"), claudecode.ProjectFolder(work), work)
	l := &launcher{process: newProcess()}
	exec := claudecode.NewExecutor(l, newTools(t), found, config.Config{ClaudeProjectsDir: t.TempDir()}, nil)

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
	exec := claudecode.NewExecutor(l, newTools(t), found, config.Config{ClaudeProjectsDir: t.TempDir()}, nil)

	_, err := exec.Start(t.Context(), executor.Spec{Cwd: t.TempDir(), Resume: "../escape"})

	require.ErrorIs(t, err, executor.ErrConversationNotFound)
}

func TestTheProjectFolderReplacesAllButLettersAndDigits(t *testing.T) {
	assert.Equal(t, "-tmp-x", claudecode.ProjectFolder("/tmp/x"))
	assert.Equal(t, "-Users-me-my-app-v2", claudecode.ProjectFolder("/Users/me/my_app.v2"))
}
