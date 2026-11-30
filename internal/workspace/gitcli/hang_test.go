package gitcli_test

import (
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"golang.org/x/sys/unix"

	"github.com/hubloo/hubloo/internal/workspace"
	"github.com/hubloo/hubloo/internal/workspace/gitcli"
)

func TestAGitThatIsANamedPipeHoldsNoRepository(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	require.NoError(t, unix.Mkfifo(filepath.Join(dir, ".git"), 0o600))
	// A git that cannot run: the folder must be answered without it.
	repo := gitcli.NewWithOptions(zerolog.Nop(), gitcli.Options{Binary: filepath.Join(t.TempDir(), "no-git")})

	st, err := repo.State(t.Context(), dir)

	require.NoError(t, err)
	assert.False(t, st.IsRepo)
}

// runs counts the lines of the file runs of dir, one per run of the fake git.
func runs(t *testing.T, dir string) int {
	t.Helper()
	out, err := os.ReadFile(filepath.Join(dir, "runs")) //nolint:gosec // a file of the test
	if errors.Is(err, os.ErrNotExist) {
		return 0
	}
	require.NoError(t, err)
	return strings.Count(string(out), "\n")
}

func TestOneGitAtATimeRunsInAFolder(t *testing.T) {
	t.Parallel()
	opts, dir := fakeGit(t, `mkdir "$PWD/running" 2>/dev/null || echo x >> "$PWD/overlap"
echo x >> "$PWD/runs"
sleep 0.1
rmdir "$PWD/running"
exit 1`)
	repo := gitcli.NewWithOptions(zerolog.Nop(), opts)

	var all sync.WaitGroup
	for range 4 {
		all.Go(func() {
			_, err := repo.State(t.Context(), dir)
			assert.Error(t, err)
		})
	}
	all.Wait()

	assert.Equal(t, 4, runs(t, dir))
	assert.NoFileExists(t, filepath.Join(dir, "overlap"))
}

func TestAFolderWhoseGitTimedOutGoesWithoutGitForAWhile(t *testing.T) {
	t.Parallel()
	opts, dir := fakeGit(t, `echo x >> "$PWD/runs"
exec sleep 5`)
	opts.Timeout = 100 * time.Millisecond
	repo := gitcli.NewWithOptions(zerolog.Nop(), opts)
	_, err := repo.State(t.Context(), dir)
	require.ErrorIs(t, err, workspace.ErrGitTimeout)

	start := time.Now()
	_, err = repo.State(t.Context(), dir)

	require.ErrorIs(t, err, workspace.ErrGitTimeout)
	assert.Less(t, time.Since(start), 50*time.Millisecond)
	assert.Equal(t, 1, runs(t, dir))
	require.Eventually(t, func() bool {
		_, err := repo.State(t.Context(), dir)
		return errors.Is(err, workspace.ErrGitTimeout) && runs(t, dir) == 2
	}, 3*time.Second, 20*time.Millisecond)
}

func TestAGitThatTimesOutIsKilledWithWhatItStarted(t *testing.T) {
	t.Parallel()
	opts, dir := fakeGit(t, `sleep 30 >/dev/null 2>&1 &
echo $! > "$PWD/child"
wait`)
	opts.Timeout = 200 * time.Millisecond
	repo := gitcli.NewWithOptions(zerolog.Nop(), opts)

	_, err := repo.State(t.Context(), dir)

	require.ErrorIs(t, err, workspace.ErrGitTimeout)
	out, err := os.ReadFile(filepath.Join(dir, "child")) //nolint:gosec // a file of the test
	require.NoError(t, err)
	pid, err := strconv.Atoi(strings.TrimSpace(string(out)))
	require.NoError(t, err)
	assert.Eventually(t, func() bool {
		return errors.Is(syscall.Kill(pid, 0), syscall.ESRCH)
	}, 3*time.Second, 20*time.Millisecond, "the command git started outlives it")
}
