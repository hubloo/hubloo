// Package fsnotify follows the git state of folders through the notifications of the file
// system: the git directories and the top of the working tree, read again a moment after they
// settle, at least every so often, and at once when poked.
package fsnotify

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"path/filepath"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/workspace"
)

// Module provides the Watcher, closed when the process stops.
var Module = fx.Module("fsnotify", fx.Provide(func(lc fx.Lifecycle, repo workspace.GitRepository, log zerolog.Logger) workspace.Watcher {
	w := New(repo, log)
	lc.Append(fx.StopHook(w.Close))
	return w
}))

const (
	// DefaultDebounce is how long the files must stay quiet before the state is read again: a
	// commit or a checkout touches many files in a row.
	DefaultDebounce = 300 * time.Millisecond
	// DefaultRefresh is the longest the state goes without being read again, for the changes
	// no notification reaches: files deep in the working tree.
	DefaultRefresh = 30 * time.Second
	// changesBuffer lets a slow reader fall a few changes behind before the folders wait.
	changesBuffer = 64
)

// Options tune the timing of a Watcher.
type Options struct {
	// Debounce is DefaultDebounce when zero.
	Debounce time.Duration
	// Refresh is DefaultRefresh when zero.
	Refresh time.Duration
}

type watcher struct {
	repo    workspace.GitRepository
	log     zerolog.Logger
	opts    Options
	changes chan workspace.Change

	paths *paths

	mu      sync.Mutex
	folders map[string]*folder
	closed  bool
	wg      sync.WaitGroup
}

// New returns a Watcher reading the states through repo.
func New(repo workspace.GitRepository, log zerolog.Logger) workspace.Watcher {
	return NewWithOptions(repo, log, Options{})
}

// NewWithOptions is New with the timing of opts.
func NewWithOptions(repo workspace.GitRepository, log zerolog.Logger, opts Options) workspace.Watcher {
	if opts.Debounce <= 0 {
		opts.Debounce = DefaultDebounce
	}
	if opts.Refresh <= 0 {
		opts.Refresh = DefaultRefresh
	}
	return &watcher{
		repo:    repo,
		log:     log,
		opts:    opts,
		changes: make(chan workspace.Change, changesBuffer),
		paths:   newPaths(log),
		folders: map[string]*folder{},
	}
}

func (w *watcher) Changes() <-chan workspace.Change {
	return w.changes
}

func (w *watcher) Watch(ctx context.Context, dir string) (workspace.State, error) {
	dir = filepath.Clean(dir)
	if st, ok, err := w.again(dir); ok || err != nil {
		return st, err
	}
	loopCtx, cancel := context.WithCancel(context.Background())
	f := &folder{
		w:        w,
		dir:      dir,
		touched:  make(chan struct{}, 1),
		poke:     make(chan struct{}, 1),
		cancel:   cancel,
		watched:  map[string]bool{},
		watchers: 1,
		log:      w.log.With().Str("dir", dir).Logger(),
	}
	// The folder is watched before it is read, so that a change made meanwhile, a repository
	// being created in it for one, is read again.
	f.follow(ctx, workspace.State{}, false)
	// git runs without the lock, so that a slow repository holds back no other folder.
	st, readErr := w.repo.State(ctx, dir)
	if readErr != nil {
		// The folder is followed all the same: its state is read again until it can be.
		st = workspace.State{}
		readErr = fmt.Errorf("read the state of %s: %w", dir, readErr)
	}
	// The files are looked at before the lock, so that a slow file system holds back no Watch,
	// Unwatch, Poke or Close.
	f.follow(ctx, st, readErr != nil)
	w.mu.Lock()
	defer w.mu.Unlock()
	if other, ok := w.folders[dir]; ok || w.closed {
		f.watched = w.paths.set(ctx, f, f.watched, nil, nil)
		cancel()
		if w.closed {
			return workspace.State{}, workspace.ErrWatcherClosed
		}
		// Watched by another call in the meantime.
		other.watchers++
		return other.current(), readErr
	}
	f.state = st
	w.folders[dir] = f
	// Cut short by ctx, the state or the paths were not all read: the loop reads them soon.
	unread := readErr != nil || ctx.Err() != nil
	w.wg.Go(func() { f.loop(loopCtx, unread) })
	return st, readErr
}

// again counts one more Watch of a folder already watched and returns its state.
func (w *watcher) again(dir string) (workspace.State, bool, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.closed {
		return workspace.State{}, false, workspace.ErrWatcherClosed
	}
	f, ok := w.folders[dir]
	if !ok {
		return workspace.State{}, false, nil
	}
	f.watchers++
	return f.current(), true, nil
}

func (w *watcher) Unwatch(dir string) {
	dir = filepath.Clean(dir)
	w.mu.Lock()
	defer w.mu.Unlock()
	f, ok := w.folders[dir]
	if !ok {
		return
	}
	f.watchers--
	if f.watchers > 0 {
		return
	}
	delete(w.folders, dir)
	f.cancel()
}

func (w *watcher) Poke(dir string) {
	w.mu.Lock()
	f, ok := w.folders[filepath.Clean(dir)]
	w.mu.Unlock()
	if !ok {
		return
	}
	select {
	case f.poke <- struct{}{}:
	default:
		// A poke is already waiting: it reads the state after this one too.
	}
}

func (w *watcher) Close() error {
	w.mu.Lock()
	if w.closed {
		w.mu.Unlock()
		return nil
	}
	w.closed = true
	for dir, f := range w.folders {
		delete(w.folders, dir)
		f.cancel()
	}
	w.mu.Unlock()
	w.wg.Wait()
	w.paths.close()
	close(w.changes)
	return nil
}

// folder is one watched folder and the goroutine that follows it.
type folder struct {
	w       *watcher
	dir     string
	touched chan struct{}
	poke    chan struct{}
	cancel  context.CancelFunc
	log     zerolog.Logger

	// watchers is guarded by the mutex of the watcher.
	watchers int

	stateMu sync.Mutex
	state   workspace.State

	// watched belongs to the goroutine of the folder once it runs.
	watched map[string]bool
}

func (f *folder) current() workspace.State {
	f.stateMu.Lock()
	defer f.stateMu.Unlock()
	return f.state
}

// touch tells the folder that one of its paths changed; it never waits.
func (f *folder) touch() {
	select {
	case f.touched <- struct{}{}:
	default:
	}
}

// loop follows the folder until its last Unwatch; unread, its state is read again after a quiet
// moment.
func (f *folder) loop(ctx context.Context, unread bool) {
	defer func() { f.watched = f.w.paths.set(context.WithoutCancel(ctx), f, f.watched, nil, nil) }()
	debounce := time.NewTimer(time.Hour)
	debounce.Stop()
	defer debounce.Stop()
	refresh := time.NewTicker(f.w.opts.Refresh)
	defer refresh.Stop()
	// git can fail on files caught in the middle of a change, a repository being created for
	// one, or on a repository broken for good: a failed read is tried again, less and less
	// often, and the periodic refresh waits for that retry.
	backoff := f.w.opts.Debounce
	failures := 0
	if unread {
		debounce.Reset(backoff)
	}
	for {
		select {
		case <-ctx.Done():
			return
		case <-f.touched:
			debounce.Reset(f.w.opts.Debounce)
			continue
		case <-debounce.C:
		case <-refresh.C:
			if failures > 0 {
				continue
			}
		case <-f.poke:
		}
		grew, err := f.refresh(ctx, failures == 0)
		if err == nil {
			backoff, failures = f.w.opts.Debounce, 0
			if grew {
				// What changed between the read and the new watches went unseen: read
				// again once it settles.
				debounce.Reset(backoff)
			}
			continue
		}
		failures++
		debounce.Reset(backoff)
		// A git that timed out is held back by the GitRepository, which answers at once
		// meanwhile: asking every refresh keeps the state late by no more than one once git
		// answers again.
		ceiling := maxBackoff
		if errors.Is(err, workspace.ErrGitTimeout) {
			ceiling = min(ceiling, f.w.opts.Refresh)
		}
		backoff = min(2*backoff, max(f.w.opts.Debounce, ceiling))
	}
}

// maxBackoff is the longest wait between two reads of a state git keeps failing to read, unless a
// file changes or the folder is poked.
const maxBackoff = 5 * time.Minute

// refresh reads the state again and delivers it when it changed; it tells whether new paths are
// watched since and returns why the state could not be read, and warns of a failure when told
// to. A deleted folder has the state of a folder outside any repository, and is followed until
// it comes back.
func (f *folder) refresh(ctx context.Context, warn bool) (grew bool, failure error) {
	st, err := f.w.repo.State(ctx, f.dir)
	if errors.Is(err, workspace.ErrDirectoryNotFound) {
		st, err = workspace.State{}, nil
	}
	if err != nil {
		if ctx.Err() == nil {
			event := f.log.Debug()
			if warn {
				event = f.log.Warn()
			}
			event.Err(err).Msg("read the git state")
		}
		return f.follow(ctx, f.current(), true), err
	}
	// A branch named feat/x lives in a folder of refs/heads created with it.
	grew = f.follow(ctx, st, false)
	previous := f.current()
	if st != previous {
		f.stateMu.Lock()
		f.state = st
		f.stateMu.Unlock()
		select {
		case f.w.changes <- workspace.Change{Dir: f.dir, State: st}:
		case <-ctx.Done():
		}
	}
	return grew, nil
}

// follow watches what changes the state of st: the top of the working tree, for files created
// or removed there; the git directory of the worktree, for HEAD and the index; the common git
// directory, for packed-refs, which a fetch rewrites, and FETCH_HEAD; and the folders of the
// local branches. A folder tells only of its entries added, removed or renamed, the way git
// writes, not of the files written in it: an edit in the working tree is left to the periodic
// refresh and to Poke. The remote branches are left to the periodic refresh and to Poke, since a repository
// can hold thousands of them. The folder itself is watched even outside a repository, to see one
// appear, and while it does not exist its nearest existing parent is, to see it come back. A
// .git that holds no readable repository yet, or failed to read, is watched too: git creates it
// first, then fills it. Every file-system call is bounded, and a path whose call does not return
// in time is left out. It tells whether paths were added.
func (f *folder) follow(ctx context.Context, st workspace.State, failed bool) bool {
	want := map[string]bool{}
	if top, ok := existing(ctx, f.dir); ok {
		want[top] = true
	}
	if !st.IsRepo || failed {
		dotGit := filepath.Join(f.dir, ".git")
		lstat := lstat
		if found, ok := bounded(ctx, "lstat", dotGit, func() bool {
			_, err := lstat(dotGit)
			return err == nil
		}); ok && found {
			want[dotGit] = true
		}
	}
	if st.IsRepo {
		want[st.Root] = true
		want[st.GitDir] = true
		want[st.CommonDir] = true
		// A fetch writes FETCH_HEAD in place: no entry of the folder is added or removed.
		want[filepath.Join(st.CommonDir, "FETCH_HEAD")] = true
		heads := filepath.Join(st.CommonDir, "refs", "heads")
		folders, _ := bounded(ctx, "walk", heads, func() []string {
			var folders []string
			_ = filepath.WalkDir(heads, func(path string, d fs.DirEntry, err error) error {
				if err == nil && d.IsDir() {
					folders = append(folders, path)
				}
				return nil
			})
			return folders
		})
		for _, path := range folders {
			want[path] = true
		}
	}
	previous := f.watched
	probed := f.w.paths.probe(ctx, previous, want)
	f.watched = f.w.paths.set(ctx, f, previous, want, probed)
	for path := range f.watched {
		if !previous[path] {
			return true
		}
	}
	return false
}

// existing returns dir, or its nearest parent that exists when it does not; a path whose stat
// does not answer in time counts as missing. It fails only once ctx is done.
func existing(ctx context.Context, dir string) (string, bool) {
	for {
		if st, ok := statOf(ctx, dir); ok && st.err == nil {
			return dir, true
		}
		if ctx.Err() != nil {
			return "", false
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return dir, true
		}
		dir = parent
	}
}
