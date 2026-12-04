package fsnotify

import (
	"context"
	"errors"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"time"

	"github.com/rs/zerolog"
)

// event is a change of a watched path.
type event struct {
	// path is the watched path, or an entry of a watched folder.
	path string
	// gone tells that the path was removed or renamed: its watch is dropped.
	gone bool
}

// paths is the one notifier of a Watcher: a path is watched once however many folders need it
// (the worktrees of a repository share its common git directory), and its events go to every
// folder that needs it.
type paths struct {
	log zerolog.Logger

	// mu orders the changes of the watched paths; the events never wait for it.
	mu       sync.Mutex
	notifier *notifier
	done     chan struct{}
	owners   map[string]map[*folder]bool
	closed   bool

	// routes is a copy of owners the events read without locking.
	routes atomic.Pointer[map[string][]*folder]

	// gone holds the watched paths removed or renamed: the system dropped their watch, so a
	// path created again under the same name is watched again.
	goneMu sync.Mutex
	gone   map[string]bool
}

func newPaths(log zerolog.Logger) *paths {
	p := &paths{log: log, owners: map[string]map[*folder]bool{}, gone: map[string]bool{}}
	p.routes.Store(&map[string][]*folder{})
	return p
}

// set makes f need exactly the paths of want, and returns the paths it now holds. A path f does
// not hold yet is watched only when probed says it can be; adding its watch is bounded as the
// probe is, so the lock is never held long.
func (p *paths) set(ctx context.Context, f *folder, held, want, probed map[string]bool) map[string]bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.goneMu.Lock()
	for path := range p.gone {
		delete(p.owners, path)
		if p.notifier != nil {
			p.notifier.remove(path)
		}
	}
	clear(p.gone)
	p.goneMu.Unlock()
	next := map[string]bool{}
	for path := range held {
		if want[path] && p.owners[path][f] {
			next[path] = true
			continue
		}
		p.release(f, path)
	}
	for path := range want {
		if !next[path] && p.hold(ctx, f, path, probed[path]) {
			next[path] = true
		}
	}
	p.publish()
	return next
}

func (p *paths) hold(ctx context.Context, f *folder, path string, watchable bool) bool {
	if p.closed {
		return false
	}
	if owners, ok := p.owners[path]; ok {
		owners[f] = true
		return true
	}
	if !watchable {
		return false
	}
	if p.notifier == nil {
		n, err := newNotifier(p.log)
		if err != nil {
			p.log.Warn().Err(err).Msg("watch the files")
			return false
		}
		p.notifier, p.done = n, make(chan struct{})
		go p.run(n, p.done)
	}
	n := p.notifier
	err, ok := bounded(ctx, "add", path, func() error { return n.add(path) })
	if !ok {
		return false
	}
	if err != nil {
		if !errors.Is(err, fs.ErrNotExist) {
			p.log.Warn().Err(err).Str("path", path).Msg("watch a folder")
		}
		return false
	}
	p.owners[path] = map[*folder]bool{f: true}
	return true
}

func (p *paths) release(f *folder, path string) {
	owners, ok := p.owners[path]
	if !ok {
		return
	}
	delete(owners, f)
	if len(owners) > 0 {
		return
	}
	delete(p.owners, path)
	// The path may be gone already, and its watch with it.
	p.notifier.remove(path)
}

func (p *paths) publish() {
	routes := make(map[string][]*folder, len(p.owners))
	for path, owners := range p.owners {
		for f := range owners {
			routes[path] = append(routes[path], f)
		}
	}
	p.routes.Store(&routes)
}

// run hands each event to the folders watching the path or its parent.
func (p *paths) run(n *notifier, done chan struct{}) {
	defer close(done)
	for ev := range n.events() {
		routes := *p.routes.Load()
		if ev.gone {
			if _, watched := routes[ev.path]; watched {
				p.goneMu.Lock()
				p.gone[ev.path] = true
				p.goneMu.Unlock()
			}
		}
		for _, f := range routes[ev.path] {
			f.touch()
		}
		for _, f := range routes[filepath.Dir(ev.path)] {
			f.touch()
		}
	}
}

// close stops watching every path.
func (p *paths) close() {
	p.mu.Lock()
	p.closed = true
	n, done := p.notifier, p.done
	p.mu.Unlock()
	if n == nil {
		return
	}
	n.close()
	<-done
}

// What bounds the file-system calls of the watcher; variables, for the tests to shorten and hang.
var (
	// probeTimeout bounds how long a file-system call on a path may take before the path is left
	// alone: a folder macOS guards behind a permission the service lacks, or a mount that sleeps,
	// may hold a call for good.
	probeTimeout = 2 * time.Second
	// probeRetry is how long a path whose call did not return in time stays alone once that call
	// has returned: a mount that slept may have woken.
	probeRetry = 5 * time.Minute
	// opens says whether path opens the way the notifier opens it.
	opens = openPath
	// stat and lstat read the attributes of a path.
	stat  = os.Stat
	lstat = os.Lstat
)

// callKey names a file-system call: what it does, and on which path.
type callKey struct {
	op, path string
}

// fsCall is a file-system call running, or that did not return in time.
type fsCall struct {
	// done is closed once the call returned, if ever, result set and the call forgotten unless a
	// wait gave up on it.
	done   chan struct{}
	result any
	// gaveUp is when a wait for the call gave up for its timeout, in Unix nanoseconds; zero
	// while none did.
	gaveUp atomic.Int64
}

// calls holds the file-system calls running, and those that did not return in time for
// probeRetry after they returned. A call on a path joins the same call running, so that no two
// ever pile up, and is not made while the same call hangs or hung lately.
var calls sync.Map

// bounded makes call, the file-system call op on path, and returns its result, or false when the
// same call hangs or hung lately, when it takes longer than probeTimeout, or once ctx is done. A
// call runs on in the background until it returns: no lock is ever held across it.
func bounded[T any](ctx context.Context, op, path string, call func() T) (T, bool) {
	var zero T
	key := callKey{op, path}
	c := &fsCall{done: make(chan struct{})}
	for {
		if ctx.Err() != nil {
			return zero, false
		}
		v, running := calls.LoadOrStore(key, c)
		if !running {
			go func() {
				c.result = call()
				// Forgotten first: whoever saw the call return must find it gone.
				if c.gaveUp.Load() == 0 {
					calls.CompareAndDelete(key, c)
				}
				close(c.done)
			}()
			break
		}
		other := v.(*fsCall)
		gaveUp := other.gaveUp.Load()
		select {
		case <-other.done:
			if gaveUp != 0 && time.Since(time.Unix(0, gaveUp)) < probeRetry {
				return zero, false
			}
			calls.CompareAndDelete(key, other)
			continue
		default:
		}
		if gaveUp != 0 {
			return zero, false
		}
		c = other
		break
	}
	timer := time.NewTimer(probeTimeout)
	defer timer.Stop()
	select {
	case <-c.done:
		// A nil interface, a nil error for one, holds no T.
		v, _ := c.result.(T)
		return v, true
	case <-timer.C:
		c.gaveUp.CompareAndSwap(0, time.Now().UnixNano())
	case <-ctx.Done():
	}
	return zero, false
}

// statResult is what a stat of a path answered.
type statResult struct {
	mode fs.FileMode
	err  error
}

// statOf stats path within the bounds of bounded.
func statOf(ctx context.Context, path string) (statResult, bool) {
	stat := stat
	return bounded(ctx, "stat", path, func() statResult {
		info, err := stat(path)
		if err != nil {
			return statResult{err: err}
		}
		return statResult{mode: info.Mode()}
	})
}

// watchable says whether path is a folder or a regular file that opens in time: opening anything
// else to watch it, a named pipe above all, may block for good.
func watchable(ctx context.Context, path string) bool {
	st, ok := statOf(ctx, path)
	if !ok || st.err != nil || (!st.mode.IsDir() && !st.mode.IsRegular()) {
		return false
	}
	open := opens
	opened, ok := bounded(ctx, "open", path, func() bool { return open(path) })
	return ok && opened
}

// probe says, for each path of want that f does not hold, or holds but saw removed, whether it can
// be watched. It runs without the lock of p, for set to take its answers.
func (p *paths) probe(ctx context.Context, held, want map[string]bool) map[string]bool {
	p.goneMu.Lock()
	gone := maps.Clone(p.gone)
	p.goneMu.Unlock()
	probed := map[string]bool{}
	for path := range want {
		if !held[path] || gone[path] {
			probed[path] = watchable(ctx, path)
		}
	}
	return probed
}
