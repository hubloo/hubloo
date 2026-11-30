package fsnotify_test

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"go.uber.org/goleak"

	"github.com/hubloo/hubloo/internal/workspace"
	"github.com/hubloo/hubloo/internal/workspace/fsnotify"
	"github.com/hubloo/hubloo/internal/workspace/gitcli"
	"github.com/hubloo/hubloo/internal/workspace/workspacetest"
)

func TestMain(m *testing.M) {
	goleak.VerifyTestMain(m)
}

// fast is a timing short enough for tests, the periodic refresh out of the way.
var fast = fsnotify.Options{Debounce: 20 * time.Millisecond, Refresh: time.Hour}

// counting wraps a GitRepository and counts the states it reads.
type counting struct {
	workspace.GitRepository
	calls atomic.Int64
}

func (c *counting) State(ctx context.Context, dir string) (workspace.State, error) {
	c.calls.Add(1)
	return c.GitRepository.State(ctx, dir) //nolint:wrapcheck // a test double
}

// scripted answers the states it is given, the last one again once they run out.
type scripted struct {
	workspace.GitRepository
	mu       sync.Mutex
	states   []workspace.State
	err      error
	failures int
}

func (s *scripted) State(context.Context, string) (workspace.State, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.err != nil {
		return workspace.State{}, s.err
	}
	if s.failures > 0 {
		s.failures--
		return workspace.State{}, errors.New("caught in the middle")
	}
	st := s.states[0]
	if len(s.states) > 1 {
		s.states = s.states[1:]
	}
	return st, nil
}

func (s *scripted) fail(err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.err = err
}

func start(t *testing.T, repo workspace.GitRepository, opts fsnotify.Options) workspace.Watcher {
	t.Helper()
	w := fsnotify.NewWithOptions(repo, zerolog.Nop(), opts)
	t.Cleanup(func() { _ = w.Close() })
	return w
}

func next(t *testing.T, w workspace.Watcher) workspace.Change {
	t.Helper()
	select {
	case change := <-w.Changes():
		return change
	case <-time.After(5 * time.Second):
		require.FailNow(t, "no change")
		return workspace.Change{}
	}
}

// until waits for a change whose state satisfies ok.
func until(t *testing.T, w workspace.Watcher, ok func(workspace.State) bool) {
	t.Helper()
	for !ok(next(t, w).State) {
	}
}

func quiet(t *testing.T, w workspace.Watcher, d time.Duration) {
	t.Helper()
	select {
	case change := <-w.Changes():
		assert.Failf(t, "unexpected change", "%+v", change)
	case <-time.After(d):
	}
}

func TestWatchReturnsTheStateAndFollowsACommit(t *testing.T) {
	t.Parallel()
	r := workspacetest.NewRepo(t)
	r.Commit("a.txt", "1\n", "start")
	w := start(t, gitcli.New(zerolog.Nop()), fast)

	st, err := w.Watch(t.Context(), r.Dir)
	require.NoError(t, err)
	assert.Equal(t, "main", st.Branch)
	sha, _ := r.Commit("a.txt", "2\n", "next")

	for {
		change := next(t, w)
		assert.Equal(t, r.Dir, change.Dir)
		if change.State.Head == sha[:7] {
			break
		}
	}
}

func TestWatchFollowsANewBranchInAFolderOfRefs(t *testing.T) {
	t.Parallel()
	r := workspacetest.NewRepo(t)
	r.Commit("a.txt", "1\n", "start")
	w := start(t, gitcli.New(zerolog.Nop()), fast)
	_, err := w.Watch(t.Context(), r.Dir)
	require.NoError(t, err)

	r.Git("switch", "--quiet", "--create", "feat/thing")

	until(t, w, func(st workspace.State) bool { return st.Branch == "feat/thing" })
	sha, _ := r.Commit("b.txt", "1\n", "on the branch")
	until(t, w, func(st workspace.State) bool { return st.Head == sha[:7] })
}

func TestWatchSeesARepositoryAppear(t *testing.T) {
	t.Parallel()
	dir := workspacetest.Dir(t)
	w := start(t, gitcli.New(zerolog.Nop()), fast)
	st, err := w.Watch(t.Context(), dir)
	require.NoError(t, err)
	require.False(t, st.IsRepo)

	workspacetest.Open(t, dir).Git("init", "--quiet", "--initial-branch=main", ".")

	until(t, w, func(st workspace.State) bool { return st.IsRepo })
}

func TestWatchSeesARepositoryFilledLongAfterItsGitFolder(t *testing.T) {
	t.Parallel()
	dir := workspacetest.Dir(t)
	require.NoError(t, os.Mkdir(filepath.Join(dir, ".git"), 0o700))
	w := start(t, gitcli.New(zerolog.Nop()), fast)
	_, err := w.Watch(t.Context(), dir)
	require.Error(t, err)
	// Long enough for the first reads to fail and their retries to slow down.
	time.Sleep(300 * time.Millisecond)

	workspacetest.Open(t, dir).Git("init", "--quiet", "--initial-branch=main", ".")

	select {
	case change := <-w.Changes():
		assert.True(t, change.State.IsRepo)
	case <-time.After(3 * time.Second):
		require.FailNow(t, "the repository was not seen")
	}
}

func TestWatchReadsAgainAsSoonAsAGitFolderBeingFilledChanges(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	require.NoError(t, os.Mkdir(filepath.Join(dir, ".git"), 0o700))
	repo := &scripted{states: []workspace.State{{Branch: "filled"}}, failures: 1 << 20}
	w := start(t, repo, fast)
	_, err := w.Watch(t.Context(), dir)
	require.Error(t, err)
	// The failed reads are now retried more than a second apart.
	time.Sleep(1400 * time.Millisecond)
	repo.mu.Lock()
	repo.failures = 0
	repo.mu.Unlock()

	require.NoError(t, os.WriteFile(filepath.Join(dir, ".git", "HEAD"), []byte("ref: refs/heads/main\n"), 0o600))

	select {
	case change := <-w.Changes():
		assert.Equal(t, "filled", change.State.Branch)
	case <-time.After(600 * time.Millisecond):
		require.FailNow(t, "the change inside .git went unnoticed")
	}
}

func TestWatchStopsReadingOnceSettled(t *testing.T) {
	t.Parallel()
	r := workspacetest.NewRepo(t)
	r.Commit("a.txt", "1\n", "start")
	repo := &counting{GitRepository: gitcli.New(zerolog.Nop())}
	w := start(t, repo, fast)
	_, err := w.Watch(t.Context(), r.Dir)
	require.NoError(t, err)
	r.Write("b.txt", "new\n")
	next(t, w)
	time.Sleep(200 * time.Millisecond)

	settled := repo.calls.Load()
	time.Sleep(200 * time.Millisecond)

	// Reading the state must not touch what is watched, or it would read it forever.
	assert.Equal(t, settled, repo.calls.Load())
}

func TestPokeReadsAChangeNoNotificationReaches(t *testing.T) {
	t.Parallel()
	r := workspacetest.NewRepo(t)
	r.Commit("deep/down/a.txt", "1\n", "start")
	w := start(t, gitcli.New(zerolog.Nop()), fast)
	_, err := w.Watch(t.Context(), r.Dir)
	require.NoError(t, err)

	r.Write("deep/down/a.txt", "1\n2\n")
	w.Poke(r.Dir + "/")

	until(t, w, func(st workspace.State) bool { return st.Added == 1 })
}

func TestRefreshReadsTheStatePeriodically(t *testing.T) {
	t.Parallel()
	repo := &scripted{states: []workspace.State{{Branch: "a"}, {Branch: "b"}}}
	w := start(t, repo, fsnotify.Options{Refresh: 10 * time.Millisecond})
	dir := t.TempDir()

	st, err := w.Watch(t.Context(), dir)

	require.NoError(t, err)
	assert.Equal(t, "a", st.Branch)
	assert.Equal(t, workspace.Change{Dir: dir, State: workspace.State{Branch: "b"}}, next(t, w))
	quiet(t, w, 50*time.Millisecond)
}

func TestPokeDeliversOnlyAChangedState(t *testing.T) {
	t.Parallel()
	repo := &scripted{states: []workspace.State{{Branch: "a"}, {Branch: "a"}, {Branch: "b"}}}
	w := start(t, repo, fast)
	dir := t.TempDir()
	_, err := w.Watch(t.Context(), dir)
	require.NoError(t, err)

	w.Poke(dir)
	quiet(t, w, 50*time.Millisecond)
	w.Poke(dir)

	assert.Equal(t, "b", next(t, w).State.Branch)
}

func TestPokeIgnoresAFolderNotWatched(t *testing.T) {
	t.Parallel()
	w := start(t, &scripted{states: []workspace.State{{}}}, fast)

	w.Poke(t.TempDir())

	quiet(t, w, 20*time.Millisecond)
}

func TestARefreshThatFailsKeepsTheLastState(t *testing.T) {
	t.Parallel()
	repo := &scripted{states: []workspace.State{{Branch: "a"}, {Branch: "b"}}}
	w := start(t, repo, fast)
	dir := t.TempDir()
	_, err := w.Watch(t.Context(), dir)
	require.NoError(t, err)
	repo.fail(errors.New("git broke"))

	w.Poke(dir)
	quiet(t, w, 50*time.Millisecond)
	repo.fail(nil)
	w.Poke(dir)

	assert.Equal(t, "b", next(t, w).State.Branch)
}

func TestAFailedReadAfterAChangeIsTriedOnceMore(t *testing.T) {
	t.Parallel()
	repo := &scripted{states: []workspace.State{{Branch: "a"}, {Branch: "b"}}}
	w := start(t, repo, fast)
	dir := t.TempDir()
	_, err := w.Watch(t.Context(), dir)
	require.NoError(t, err)
	repo.mu.Lock()
	repo.failures = 1
	repo.mu.Unlock()

	require.NoError(t, os.WriteFile(filepath.Join(dir, "new"), nil, 0o600))

	assert.Equal(t, "b", next(t, w).State.Branch)
}

func TestAStateThatKeepsFailingIsReadLessAndLessOften(t *testing.T) {
	t.Parallel()
	repo := &counting{GitRepository: &scripted{err: errors.New("broken for good")}}
	w := start(t, repo, fsnotify.Options{Debounce: 20 * time.Millisecond, Refresh: 5 * time.Millisecond})
	dir := t.TempDir()
	_, err := w.Watch(t.Context(), dir)
	require.Error(t, err)

	time.Sleep(400 * time.Millisecond)

	// 20, 40, 80 and 160 ms apart: the periodic refresh waits for the retry.
	assert.LessOrEqual(t, repo.calls.Load(), int64(8))
}

func TestWatchFollowsAFolderWhoseStateCannotBeReadYet(t *testing.T) {
	t.Parallel()
	w := start(t, gitcli.New(zerolog.Nop()), fast)
	dir := filepath.Join(workspacetest.Dir(t), "missing")

	_, err := w.Watch(t.Context(), dir)
	require.ErrorIs(t, err, workspace.ErrDirectoryNotFound)
	require.NoError(t, os.Mkdir(dir, 0o700))
	workspacetest.Open(t, dir).Git("init", "--quiet", "--initial-branch=main", ".")

	until(t, w, func(st workspace.State) bool { return st.IsRepo })
}

func TestWatchReadsAgainAStateItFailedToRead(t *testing.T) {
	t.Parallel()
	repo := &scripted{states: []workspace.State{{Branch: "a"}}, failures: 1}
	w := start(t, repo, fast)
	dir := t.TempDir()

	_, err := w.Watch(t.Context(), dir)
	require.Error(t, err)
	_, err = w.Watch(t.Context(), dir)
	require.NoError(t, err)

	assert.Equal(t, "a", next(t, w).State.Branch)
}

func TestWatchingTwiceNeedsTwoUnwatch(t *testing.T) {
	t.Parallel()
	repo := &scripted{states: []workspace.State{{Branch: "a"}, {Branch: "b"}, {Branch: "c"}}}
	w := start(t, repo, fast)
	dir := t.TempDir()

	first, err := w.Watch(t.Context(), dir)
	require.NoError(t, err)
	second, err := w.Watch(t.Context(), dir)
	require.NoError(t, err)
	assert.Equal(t, first, second)

	w.Unwatch(dir)
	w.Poke(dir)
	assert.Equal(t, "b", next(t, w).State.Branch)
	w.Unwatch(dir)
	w.Unwatch(dir)
	w.Poke(dir)
	quiet(t, w, 50*time.Millisecond)
}

func TestCloseStopsEverything(t *testing.T) {
	t.Parallel()
	repo := &scripted{states: []workspace.State{{Branch: "a"}}}
	w := fsnotify.NewWithOptions(repo, zerolog.Nop(), fast)
	_, err := w.Watch(t.Context(), t.TempDir())
	require.NoError(t, err)

	require.NoError(t, w.Close())
	require.NoError(t, w.Close())

	_, open := <-w.Changes()
	assert.False(t, open)
	_, err = w.Watch(t.Context(), t.TempDir())
	require.ErrorIs(t, err, workspace.ErrWatcherClosed)
}

func TestCloseDoesNotWaitForAReader(t *testing.T) {
	t.Parallel()
	states := make([]workspace.State, 100)
	for i := range states {
		states[i] = workspace.State{Ahead: i}
	}
	repo := &scripted{states: states}
	w := fsnotify.NewWithOptions(repo, zerolog.Nop(), fsnotify.Options{Refresh: time.Millisecond})
	_, err := w.Watch(t.Context(), t.TempDir())
	require.NoError(t, err)
	// Nobody reads: the buffer fills, then the folder waits until Close.
	time.Sleep(150 * time.Millisecond)

	done := make(chan struct{})
	go func() { _ = w.Close(); close(done) }()

	select {
	case <-done:
	case <-time.After(5 * time.Second):
		require.FailNow(t, "Close hangs")
	}
}

func TestWatchConcurrentlyFollowsTheFolderOnce(t *testing.T) {
	t.Parallel()
	repo := &scripted{states: []workspace.State{{Branch: "a"}}}
	w := start(t, repo, fast)
	dir := t.TempDir()

	var wg sync.WaitGroup
	for range 8 {
		wg.Go(func() {
			_, err := w.Watch(t.Context(), dir)
			assert.NoError(t, err)
		})
	}
	wg.Wait()
	for range 7 {
		w.Unwatch(dir)
	}
	w.Poke(dir)
	quiet(t, w, 30*time.Millisecond)
}

func TestModuleProvidesAWatcherClosedOnStop(t *testing.T) {
	t.Parallel()
	var w workspace.Watcher

	app := fxtest.New(t, fx.Supply(zerolog.Nop()), gitcli.Module, fsnotify.Module, fx.Populate(&w))
	app.RequireStart()
	_, err := w.Watch(t.Context(), t.TempDir())
	require.NoError(t, err)
	app.RequireStop()

	_, err = w.Watch(t.Context(), t.TempDir())
	require.ErrorIs(t, err, workspace.ErrWatcherClosed)
}

func TestNewUsesTheDefaultTiming(t *testing.T) {
	t.Parallel()
	w := fsnotify.New(&scripted{states: []workspace.State{{}}}, zerolog.Nop())
	require.NoError(t, w.Close())
}

// openFiles counts the files this process holds open.
func openFiles(t *testing.T) int {
	t.Helper()
	entries, err := os.ReadDir("/dev/fd")
	require.NoError(t, err)
	return len(entries)
}

// The test runs alone, before the parallel tests, so that no other test opens files meanwhile.
func TestWatchSharesTheFilesOfARepository(t *testing.T) {
	r := workspacetest.NewRepo(t)
	sha, _ := r.Commit("a.txt", "1\n", "start")
	for i := range 300 {
		r.Write(fmt.Sprintf(".git/refs/remotes/origin/branch-%d", i), sha+"\n")
	}
	tree := filepath.Join(workspacetest.Dir(t), "tree")
	r.Git("worktree", "add", "--quiet", "-b", "tree", tree)
	w := fsnotify.NewWithOptions(gitcli.New(zerolog.Nop()), zerolog.Nop(), fast)
	t.Cleanup(func() { _ = w.Close() })
	before := openFiles(t)

	_, err := w.Watch(t.Context(), r.Dir)
	require.NoError(t, err)
	first := openFiles(t) - before
	_, err = w.Watch(t.Context(), tree)
	require.NoError(t, err)
	second := openFiles(t) - before - first

	// The remote branches are not watched, and the worktree shares the common git directory.
	assert.Less(t, first, 100)
	assert.Less(t, second, first)
}

// The test runs alone, before the parallel tests, so that no other test opens files meanwhile.
func TestWatchReleasesItsFiles(t *testing.T) {
	r := workspacetest.NewRepo(t)
	sha, _ := r.Commit("a.txt", "1\n", "start")
	// Loose refs, each a file a kqueue watcher opens.
	for i := range 300 {
		r.Write(fmt.Sprintf(".git/refs/heads/branch-%d", i), sha+"\n")
	}
	w := fsnotify.NewWithOptions(gitcli.New(zerolog.Nop()), zerolog.Nop(), fast)
	before := openFiles(t)

	for range 3 {
		_, err := w.Watch(t.Context(), r.Dir)
		require.NoError(t, err)
		w.Unwatch(r.Dir)
		require.Eventually(t, func() bool { return openFiles(t) <= before+2 }, 5*time.Second, 10*time.Millisecond)
	}
	_, err := w.Watch(t.Context(), r.Dir)
	require.NoError(t, err)
	require.NoError(t, w.Close())

	assert.LessOrEqual(t, openFiles(t), before+2)
}

func TestADeletedFolderIsReportedOnceAndFollowedBack(t *testing.T) {
	t.Parallel()
	r := workspacetest.NewRepo(t)
	r.Commit("a.txt", "1\n", "start")
	w := start(t, gitcli.New(zerolog.Nop()), fast)
	_, err := w.Watch(t.Context(), r.Dir)
	require.NoError(t, err)

	require.NoError(t, os.RemoveAll(r.Dir))
	assert.Equal(t, workspace.Change{Dir: r.Dir}, next(t, w))
	w.Poke(r.Dir)
	quiet(t, w, 50*time.Millisecond)

	// Created again under the same Watch: a worktree removed then added, a folder cloned again.
	require.NoError(t, os.Mkdir(r.Dir, 0o700))
	r.Git("init", "--quiet", "--initial-branch=back", ".")
	until(t, w, func(st workspace.State) bool { return st.Branch == "back" })
}

func TestADeletedFolderKeepsItsRefreshAndPoke(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	repo := &scripted{states: []workspace.State{{Branch: "a"}}}
	w := start(t, repo, fast)
	_, err := w.Watch(t.Context(), dir)
	require.NoError(t, err)
	repo.fail(workspace.ErrDirectoryNotFound)
	w.Poke(dir)
	require.Equal(t, workspace.Change{Dir: dir}, next(t, w))
	repo.fail(nil)
	repo.mu.Lock()
	repo.states = []workspace.State{{Branch: "b"}}
	repo.mu.Unlock()

	w.Poke(dir)

	assert.Equal(t, "b", next(t, w).State.Branch)
}
