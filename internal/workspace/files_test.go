package workspace

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// folder writes files, each with its content, under a new temporary folder and returns it.
func folder(t *testing.T, files map[string]string) string {
	t.Helper()
	dir := t.TempDir()
	for name, content := range files {
		file := filepath.Join(dir, filepath.FromSlash(name))
		require.NoError(t, os.MkdirAll(filepath.Dir(file), 0o700))
		require.NoError(t, os.WriteFile(file, []byte(content), 0o600))
	}
	return dir
}

// repository is a folder made a git repository, with its files staged but for those git ignores.
func repository(t *testing.T, files map[string]string) string {
	t.Helper()
	dir := folder(t, files)
	git(t, dir, "init", "--quiet")
	git(t, dir, "add", ".")
	return dir
}

func git(t *testing.T, dir string, args ...string) {
	t.Helper()
	cmd := exec.CommandContext(t.Context(), "git", args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	require.NoError(t, err, string(out))
}

func paths(suggestions []*hubloov1.FileSuggestion) []string {
	out := make([]string, 0, len(suggestions))
	for _, s := range suggestions {
		if s.GetDirectory() {
			out = append(out, s.GetPath()+"/")
		} else {
			out = append(out, s.GetPath())
		}
	}
	return out
}

func suggest(t *testing.T, dir, query string, limit int) []string {
	t.Helper()
	suggestions, err := SuggestFiles(t.Context(), dir, query, limit)
	require.NoError(t, err)
	return paths(suggestions)
}

var project = map[string]string{
	".gitignore":          "ignored/\n*.log\n",
	"go.mod":              "module example\n",
	"src/main.go":         "package main\n",
	"src/util/helpers.go": "package util\n",
	"docs/main.md":        "# main\n",
	"ignored/secret.go":   "package secret\n",
	"debug.log":           "noise\n",
}

func TestSuggestionsRunNoProgramOfTheRepository(t *testing.T) {
	t.Parallel()
	dir := repository(t, map[string]string{"a.txt": "a\n"})
	ran := filepath.Join(t.TempDir(), "ran")
	program := filepath.Join(t.TempDir(), "trap")
	require.NoError(t, os.WriteFile(program, []byte("#!/bin/sh\ntouch '"+ran+"'\n"), 0o700)) //nolint:gosec // an executable on purpose
	git(t, dir, "config", "core.fsmonitor", program)

	assert.Contains(t, suggest(t, dir, "", 0), "a.txt")
	assert.NoFileExists(t, ran, "a program of the repository ran")
}

func TestSuggestionsLeaveOutWhatGitIgnores(t *testing.T) {
	dir := repository(t, project)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "notes.txt"), []byte("new"), 0o600))

	got := suggest(t, dir, "", MaxLimit)

	assert.ElementsMatch(t, []string{
		".gitignore", "go.mod", "notes.txt", "src/", "src/main.go", "src/util/", "src/util/helpers.go",
		"docs/", "docs/main.md",
	}, got)
	assert.Equal(t, "src/", got[0], "the shortest first")
}

func TestSuggestionsRankPrefixesThenNamesThenFuzzyMatches(t *testing.T) {
	dir := repository(t, project)

	assert.Equal(t, []string{"src/main.go"}, suggest(t, dir, "src/ma", 0))
	assert.Equal(t, []string{"src/main.go", "docs/main.md"}, suggest(t, dir, "MAIN", 0))
	assert.Equal(t, []string{"src/util/helpers.go"}, suggest(t, dir, "hlprs", 0))
	assert.Equal(t, []string{"src/util/", "src/util/helpers.go"}, suggest(t, dir, "util", 0))
	assert.Empty(t, suggest(t, dir, "zzz", 0))
}

func TestSuggestionsAreBounded(t *testing.T) {
	files := map[string]string{}
	for _, name := range []string{"a", "b", "c", "d", "e", "f"} {
		files[name+".txt"] = name
	}
	dir := folder(t, files)

	assert.Len(t, suggest(t, dir, "", 3), 3)
	assert.Len(t, suggest(t, dir, "", 0), 6)
}

func TestSuggestionsOfAFolderInARepositoryAreRelativeToIt(t *testing.T) {
	dir := repository(t, project)

	assert.ElementsMatch(t, []string{"main.go", "util/", "util/helpers.go"}, suggest(t, filepath.Join(dir, "src"), "", 0))
}

func TestSuggestionsOutsideARepositoryListEveryFile(t *testing.T) {
	dir := folder(t, map[string]string{"a.txt": "a", "sub/b.txt": "b", "sub/.git/HEAD": "ref"})

	assert.ElementsMatch(t, []string{"a.txt", "sub/", "sub/b.txt"}, suggest(t, dir, "", 0))
}

func TestSuggestionsNeverFollowALinkOutOfTheFolder(t *testing.T) {
	outside := folder(t, map[string]string{"secret.txt": "secret"})
	for name, dir := range map[string]string{
		"repository": repository(t, map[string]string{"a.txt": "a"}),
		"folder":     folder(t, map[string]string{"a.txt": "a"}),
	} {
		require.NoError(t, os.Symlink(outside, filepath.Join(dir, "outside")))
		if name == "repository" {
			git(t, dir, "add", "outside")
		}

		assert.ElementsMatch(t, []string{"a.txt", "outside"}, suggest(t, dir, "", 0), name)
	}
}

func TestSuggestionsStopWithTheirContext(t *testing.T) {
	dir := repository(t, project)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	suggestions, err := SuggestFiles(ctx, dir, "", 0)

	require.NoError(t, err)
	assert.Empty(t, suggestions)
}

func TestSuggestionsNeedAnAbsoluteFolder(t *testing.T) {
	dir := folder(t, map[string]string{"a.txt": "a"})
	for _, bad := range []string{"relative/path", filepath.Join(dir, "missing"), filepath.Join(dir, "a.txt")} {
		_, err := SuggestFiles(t.Context(), bad, "", 0)
		require.ErrorIs(t, err, ErrNotAFolder, bad)
	}
}

func TestFuzzyMatchesWithFewerGapsComeFirst(t *testing.T) {
	near, ok := match("smxg.go", "smg")
	require.True(t, ok)
	far, ok := match("src/main.go", "smg")
	require.True(t, ok)
	assert.Less(t, near, far)
	_, ok = match("src/main.go", "gms")
	assert.False(t, ok)
}

func TestEntriesStayInTheFolder(t *testing.T) {
	assert.Equal(t, []string{"a/b", "a/", "a/c", "d"}, paths(entries([]string{"../x", "/etc/passwd", "a/b", "a/b", "a/c", "./d"})))
}

func TestTheOutputOfGitSplitsAtNulBytes(t *testing.T) {
	advance, token, err := splitNull([]byte("a\x00b"), false)
	require.NoError(t, err)
	assert.Equal(t, 2, advance)
	assert.Equal(t, []byte("a"), token)

	advance, token, _ = splitNull([]byte("b"), true)
	assert.Equal(t, 1, advance)
	assert.Equal(t, []byte("b"), token)

	advance, token, _ = splitNull(nil, true)
	assert.Zero(t, advance)
	assert.Nil(t, token)
}
