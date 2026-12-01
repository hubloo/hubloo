package system_test

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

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

func TestStatFollowsLinksAndChangesWithTheFile(t *testing.T) {
	dir := t.TempDir()
	target := script(t, dir, "true")
	link := filepath.Join(dir, "link")
	require.NoError(t, os.Symlink(target, link))
	sys := system.New()

	before, err := sys.Stat(link)
	require.NoError(t, err)
	info, err := os.Stat(target)
	require.NoError(t, err)
	assert.Equal(t, info.Size(), before.Size)
	assert.Equal(t, info.ModTime(), before.ModTime)
	assert.NotZero(t, before.Inode)
	assert.False(t, before.ChangeTime.IsZero())
	require.NoError(t, os.WriteFile(target, []byte("#!/bin/sh\nexit 0\n"), 0o700))
	after, err := sys.Stat(link)
	require.NoError(t, err)
	assert.NotEqual(t, before, after)
	_, err = sys.Stat(filepath.Join(dir, "missing"))
	assert.ErrorContains(t, err, "stat")
}

func TestStatTellsAFileRenamedOverAnotherOfTheSameSizeAndTime(t *testing.T) {
	dir := t.TempDir()
	target := script(t, dir, "true")
	copied := filepath.Join(dir, "copy")
	require.NoError(t, os.WriteFile(copied, []byte("#!/bin/sh\nexit\n"), 0o700))
	info, err := os.Stat(target)
	require.NoError(t, err)
	require.NoError(t, os.Chtimes(copied, info.ModTime(), info.ModTime()))
	sys := system.New()
	before, err := sys.Stat(target)
	require.NoError(t, err)

	require.NoError(t, os.Rename(copied, target))
	after, err := sys.Stat(target)
	require.NoError(t, err)

	assert.Equal(t, before.Size, after.Size)
	assert.Equal(t, before.ModTime, after.ModTime)
	assert.NotEqual(t, before.Inode, after.Inode)
}

func TestOutputReturnsTheStdoutOfTheExecutable(t *testing.T) {
	dir := t.TempDir()
	path := script(t, dir, `echo "$1 out"; echo err >&2`)

	got, err := system.New().Output(t.Context(), path, "the")

	require.NoError(t, err)
	assert.Equal(t, "the out\n", string(got))
}

func TestOutputGivesUpOnAChildHoldingStdoutOnceItsContextIsDone(t *testing.T) {
	path := script(t, t.TempDir(), "sleep 30 & exec sleep 30")
	ctx, cancel := context.WithTimeout(t.Context(), 100*time.Millisecond)
	defer cancel()
	began := time.Now()

	_, err := system.New().Output(ctx, path)

	require.Error(t, err)
	assert.Less(t, time.Since(began), 10*time.Second)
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
