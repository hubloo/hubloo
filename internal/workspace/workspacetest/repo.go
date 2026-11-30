// Package workspacetest builds real git repositories for tests and holds the contract every
// GitRepository passes.
package workspacetest

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

// epoch is the time of the first commit of a Repo; each next commit is one minute later, so the
// order of the commits never depends on the clock.
var epoch = time.Date(2026, 1, 2, 3, 4, 0, 0, time.UTC)

// Repo is a git repository in a temporary directory.
type Repo struct {
	t   *testing.T
	Dir string
	env []string
	n   int
}

// Dir returns a new temporary directory, its symbolic links resolved the way git shows paths.
func Dir(t *testing.T) string {
	t.Helper()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	return dir
}

// NewRepo creates a repository on the branch main, with no commit.
func NewRepo(t *testing.T) *Repo {
	t.Helper()
	r := Open(t, Dir(t))
	r.Git("init", "--quiet", "--initial-branch=main", ".")
	return r
}

// NewBare creates a bare repository, to stand for a remote.
func NewBare(t *testing.T) string {
	t.Helper()
	dir := Dir(t)
	Open(t, dir).Git("init", "--quiet", "--bare", "--initial-branch=main", ".")
	return dir
}

// Clone clones url into a new directory.
func Clone(t *testing.T, url string) *Repo {
	t.Helper()
	dir := filepath.Join(Dir(t), "clone")
	Open(t, filepath.Dir(dir)).Git("clone", "--quiet", url, dir)
	return Open(t, dir)
}

// Open returns the Repo of an existing directory, running git without the configuration of the
// machine so that no global setting (signing, hooks, default branch) changes what a test sees.
func Open(t *testing.T, dir string) *Repo {
	t.Helper()
	home := t.TempDir()
	return &Repo{t: t, Dir: dir, env: []string{
		"HOME=" + home,
		"GIT_CONFIG_NOSYSTEM=1",
		"GIT_CONFIG_GLOBAL=" + filepath.Join(home, ".gitconfig"),
		"GIT_AUTHOR_NAME=Test",
		"GIT_AUTHOR_EMAIL=test@example.com",
		"GIT_COMMITTER_NAME=Test",
		"GIT_COMMITTER_EMAIL=test@example.com",
	}}
}

// Git runs git in the repository and returns its output, trimmed.
func (r *Repo) Git(args ...string) string {
	r.t.Helper()
	return r.gitAt(time.Time{}, args...)
}

func (r *Repo) gitAt(at time.Time, args ...string) string {
	r.t.Helper()
	cmd := exec.CommandContext(r.t.Context(), "git", args...) //nolint:gosec // the arguments of a test
	cmd.Dir = r.Dir
	cmd.Env = r.env
	if !at.IsZero() {
		date := fmt.Sprintf("%d +0000", at.Unix())
		cmd.Env = append(cmd.Env[:len(cmd.Env):len(cmd.Env)], "GIT_AUTHOR_DATE="+date, "GIT_COMMITTER_DATE="+date)
	}
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	require.NoError(r.t, err, "git %s: %s", strings.Join(args, " "), stderr.String())
	return strings.TrimSpace(string(out))
}

// Write writes content into the file at name, relative to the repository, creating its folders.
func (r *Repo) Write(name, content string) {
	r.t.Helper()
	path := filepath.Join(r.Dir, name)
	require.NoError(r.t, os.MkdirAll(filepath.Dir(path), 0o750))
	require.NoError(r.t, os.WriteFile(path, []byte(content), 0o600))
}

// Commit writes content into the file at name, stages it and commits it with subject as message.
// It returns the full sha and the time of the commit.
func (r *Repo) Commit(name, content, subject string) (string, time.Time) {
	r.t.Helper()
	r.Write(name, content)
	r.Git("add", "--", name)
	at := epoch.Add(time.Duration(r.n) * time.Minute)
	r.n++
	r.gitAt(at, "commit", "--quiet", "--no-verify", "--message", subject)
	return r.Git("rev-parse", "HEAD"), at
}
