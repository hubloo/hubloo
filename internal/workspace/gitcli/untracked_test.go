package gitcli

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/workspace"
	"github.com/hubloo/hubloo/internal/workspace/workspacetest"
)

func TestStateCountsATooBigUntrackedFileAsBinary(t *testing.T) {
	t.Parallel()
	r := workspacetest.NewRepo(t)
	r.Commit("a.txt", "1\n", "start")
	r.Write("small.txt", "1\n2\n")
	// A sparse file: big to read, quick to create.
	big, err := os.Create(filepath.Join(r.Dir, "big.txt"))
	require.NoError(t, err)
	require.NoError(t, big.Truncate(maxUntrackedSize+1))
	require.NoError(t, big.Close())

	st, err := New(zerolog.Nop()).State(t.Context(), r.Dir)

	require.NoError(t, err)
	assert.Equal(t, 2, st.Added)
}

func TestStateCountsAtMostSoManyUntrackedFiles(t *testing.T) {
	t.Parallel()
	r := workspacetest.NewRepo(t)
	r.Commit("a.txt", "1\n", "start")
	require.NoError(t, os.Mkdir(filepath.Join(r.Dir, "many"), 0o700))
	for i := range maxUntrackedFiles + 50 {
		require.NoError(t, os.WriteFile(filepath.Join(r.Dir, "many", fmt.Sprintf("%04d.txt", i)), []byte("x\n"), 0o600))
	}

	st, err := New(zerolog.Nop()).State(t.Context(), r.Dir)

	require.NoError(t, err)
	assert.Equal(t, maxUntrackedFiles, st.Added)
}

func TestStateCountsAnUntrackedFileAgainOnlyWhenItChanges(t *testing.T) {
	t.Parallel()
	r := workspacetest.NewRepo(t)
	r.Commit("a.txt", "1\n", "start")
	path := filepath.Join(r.Dir, "new.txt")
	r.Write("new.txt", "a\nb\n")
	at := time.Now().Add(-time.Hour).Truncate(time.Second)
	require.NoError(t, os.Chtimes(path, at, at))
	repo := New(zerolog.Nop())
	added := func() int {
		st, err := repo.State(t.Context(), r.Dir)
		require.NoError(t, err)
		return st.Added
	}
	require.Equal(t, 2, added())

	// Same size, same time: the count is not read again.
	r.Write("new.txt", "abc\n")
	require.NoError(t, os.Chtimes(path, at, at))
	assert.Equal(t, 2, added())

	require.NoError(t, os.Chtimes(path, at.Add(time.Minute), at.Add(time.Minute)))
	assert.Equal(t, 1, added())
}

func TestCountSkipsWhatItCannotRead(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "locked.txt"), []byte("a\n"), 0o000))
	require.NoError(t, os.Mkdir(filepath.Join(root, "dir"), 0o700))
	require.NoError(t, os.Symlink("locked.txt", filepath.Join(root, "link")))

	n, err := newLineCounter().count(t.Context(), root, []string{"locked.txt", "dir", "link", "missing"})

	require.NoError(t, err)
	assert.Zero(t, n)
}

func TestCountStopsAtTheDeadline(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "a.txt"), []byte("a\n"), 0o600))
	expired, cancel := context.WithDeadline(t.Context(), time.Now().Add(-time.Second))
	defer cancel()
	cancelled, cancelNow := context.WithCancel(t.Context())
	cancelNow()

	_, err := newLineCounter().count(expired, root, []string{"a.txt"})
	require.ErrorIs(t, err, workspace.ErrGitTimeout)
	_, err = newLineCounter().count(cancelled, root, []string{"a.txt"})
	require.ErrorIs(t, err, context.Canceled)
	require.NotErrorIs(t, err, workspace.ErrGitTimeout)
	_, err = fileLines(expired, filepath.Join(root, "a.txt"))
	require.ErrorIs(t, err, workspace.ErrGitTimeout)
}

func TestFileLinesNeverWaitsOnANamedPipe(t *testing.T) {
	t.Parallel()
	fifo := filepath.Join(t.TempDir(), "pipe")
	require.NoError(t, syscall.Mkfifo(fifo, 0o600))

	n, err := fileLines(t.Context(), fifo)

	require.NoError(t, err)
	assert.Zero(t, n)
}

func TestFileLinesSkipsAFileGrownTooBig(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "big")
	require.NoError(t, os.WriteFile(path, nil, 0o600))
	require.NoError(t, os.Truncate(path, maxUntrackedSize+1))

	n, err := fileLines(t.Context(), path)

	require.NoError(t, err)
	assert.Zero(t, n)
}

// runningOut is a context whose time runs out after it was asked so many times.
type runningOut struct {
	context.Context //nolint:containedctx // the parent of the test
	left            *atomic.Int32
}

func (r runningOut) Err() error {
	if r.left.Add(-1) < 0 {
		return context.DeadlineExceeded
	}
	return nil
}

func TestCountKeepsWhatItCountedBeforeRunningOutOfTime(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	for _, name := range []string{"first.txt", "second.txt", "third.txt"} {
		require.NoError(t, os.WriteFile(filepath.Join(root, name), []byte("a\n"), 0o600))
	}
	info, err := os.Lstat(filepath.Join(root, "third.txt"))
	require.NoError(t, err)
	c := newLineCounter()
	third := counted{key: fileKey{size: info.Size(), mtime: info.ModTime()}, lines: 1}
	c.roots[root] = map[string]counted{"third.txt": third}
	left := &atomic.Int32{}
	// Enough for the first file, not for the second.
	left.Store(6)

	_, err = c.count(runningOut{Context: t.Context(), left: left}, root, []string{"first.txt", "second.txt", "third.txt"})

	require.ErrorIs(t, err, workspace.ErrGitTimeout)
	assert.Contains(t, c.roots[root], "first.txt")
	assert.NotContains(t, c.roots[root], "second.txt")
	assert.Equal(t, third, c.roots[root]["third.txt"])
}

type bareInfo struct{ os.FileInfo }

func (bareInfo) Sys() any { return nil }

func TestSameDevice(t *testing.T) {
	t.Parallel()
	a, err := os.Stat(t.TempDir())
	require.NoError(t, err)
	b, err := os.Stat(t.TempDir())
	require.NoError(t, err)

	assert.True(t, sameDevice(a, b))
	assert.False(t, sameDevice(a, bareInfo{b}))
}
