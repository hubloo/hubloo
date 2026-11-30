package system_test

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/pkg/kit/system"
)

func script(t *testing.T, dir, body string) string {
	t.Helper()
	path := filepath.Join(dir, "tool")
	require.NoError(t, os.WriteFile(path, []byte("#!/bin/sh\n"+body+"\n"), 0o700))
	return path
}

func TestLookPathFindsAnExecutableOfPath(t *testing.T) {
	dir := t.TempDir()
	path := script(t, dir, "true")
	t.Setenv("PATH", dir)

	got, err := system.New().LookPath("tool")

	require.NoError(t, err)
	assert.Equal(t, path, got)
	_, err = system.New().LookPath("missing")
	assert.ErrorContains(t, err, "look for missing")
}

func TestIsExecutableNeedsARegularFileItsOwnerMayRun(t *testing.T) {
	dir := t.TempDir()
	runnable := script(t, dir, "true")
	plain := filepath.Join(dir, "plain")
	require.NoError(t, os.WriteFile(plain, nil, 0o600))
	sys := system.New()

	assert.True(t, sys.IsExecutable(runnable))
	assert.False(t, sys.IsExecutable(plain))
	assert.False(t, sys.IsExecutable(dir))
	assert.False(t, sys.IsExecutable(filepath.Join(dir, "missing")))
}

func TestEvalSymlinksResolvesALink(t *testing.T) {
	dir, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	target := script(t, dir, "true")
	link := filepath.Join(dir, "link")
	require.NoError(t, os.Symlink(target, link))

	got, err := system.New().EvalSymlinks(link)

	require.NoError(t, err)
	assert.Equal(t, target, got)
	_, err = system.New().EvalSymlinks(filepath.Join(dir, "missing"))
	assert.ErrorContains(t, err, "resolve the links")
}

func TestOutputReturnsTheStdoutOfTheExecutable(t *testing.T) {
	dir := t.TempDir()
	path := script(t, dir, `echo "$1 out"; echo err >&2`)

	got, err := system.New().Output(t.Context(), path, "the")

	require.NoError(t, err)
	assert.Equal(t, "the out\n", string(got))
}

func TestOutputReportsAFailure(t *testing.T) {
	path := script(t, t.TempDir(), "exit 3")

	_, err := system.New().Output(t.Context(), path)

	assert.ErrorContains(t, err, "exit status 3")
}

func TestExecutableAndHomeDir(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	sys := system.New()

	exe, err := sys.Executable()
	require.NoError(t, err)
	assert.NotEmpty(t, exe)
	got, err := sys.HomeDir()
	require.NoError(t, err)
	assert.Equal(t, home, got)
}

func TestHomeDirFailsWithoutHome(t *testing.T) {
	t.Setenv("HOME", "")

	_, err := system.New().HomeDir()

	assert.ErrorContains(t, err, "home directory")
}
