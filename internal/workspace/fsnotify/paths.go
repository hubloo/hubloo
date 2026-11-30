package fsnotify

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"time"

	notify "github.com/fsnotify/fsnotify"
	"github.com/rs/zerolog"
)

// paths is the one notify watcher of a Watcher: a path is watched once however many folders need
// it (the worktrees of a repository share its common git directory), and its events go to every
// folder that needs it.
type paths struct {
	log zerolog.Logger

	// mu orders the changes of the watched paths; the events never wait for it.
	mu     sync.Mutex
	fsw    *notify.Watcher
	done   chan struct{}
	owners map[string]map[*folder]bool
	closed bool

	// routes is a copy of owners the events read without locking: fsnotify may hold its own
	// lock while it waits for its events to be read, and Add needs that lock.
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

// set makes f need exactly the paths of want, and returns the paths it now holds.
func (p *paths) set(f *folder, held, want map[string]bool) map[string]bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.goneMu.Lock()
	for path := range p.gone {
		delete(p.owners, path)
		_ = p.fsw.Remove(path)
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
		if !next[path] && p.hold(f, path) {
			next[path] = true
		}
	}
	p.publish()
	return next
}

func (p *paths) hold(f *folder, path string) bool {
	if p.closed {
		return false
	}
	if owners, ok := p.owners[path]; ok {
		owners[f] = true
		return true
	}
	if !watchable(path) {
		return false
	}
	if p.fsw == nil {
		fsw, err := notify.NewWatcher()
		if err != nil {
			p.log.Warn().Err(err).Msg("watch the files")
			return false
		}
		p.fsw, p.done = fsw, make(chan struct{})
		go p.run(fsw, p.done)
	}
	if err := p.fsw.Add(path); err != nil {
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
	_ = p.fsw.Remove(path)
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
func (p *paths) run(fsw *notify.Watcher, done chan struct{}) {
	defer close(done)
	for {
		select {
		case ev, ok := <-fsw.Events:
			if !ok {
				return
			}
			// Reading a file can change its attributes, and git reads the index each time
			// the state is read: following them would read the state forever.
			if ev.Op == notify.Chmod {
				continue
			}
			routes := *p.routes.Load()
			if ev.Has(notify.Remove) || ev.Has(notify.Rename) {
				if _, watched := routes[ev.Name]; watched {
					p.goneMu.Lock()
					p.gone[ev.Name] = true
					p.goneMu.Unlock()
				}
			}
			for _, f := range routes[ev.Name] {
				f.touch()
			}
			for _, f := range routes[filepath.Dir(ev.Name)] {
				f.touch()
			}
		case err, ok := <-fsw.Errors:
			if !ok {
				return
			}
			p.log.Warn().Err(err).Msg("watch the files")
		}
	}
}

// close stops watching every path.
func (p *paths) close() {
	p.mu.Lock()
	p.closed = true
	fsw, done := p.fsw, p.done
	p.mu.Unlock()
	if fsw == nil {
		return
	}
	_ = fsw.Close()
	<-done
}

// What bounds the probe of a path; variables, for the tests to shorten.
var (
	// probeTimeout bounds how long a path may take to open before it is left unwatched: a folder
	// macOS guards behind a permission the service lacks, or a mount that sleeps, may hold an
	// open for good.
	probeTimeout = 2 * time.Second
	// probeRetry is how long a path that did not open in time stays unwatched once its probe has
	// ended: a mount that slept may have woken.
	probeRetry = 5 * time.Minute
	// opens says whether path opens the way the notify watcher opens it.
	opens = openPath
)

// stuckProbe is the probe of a path that did not open in time.
type stuckProbe struct {
	// done is closed once the open returned, if ever.
	done chan struct{}
	// at is when the probe gave up.
	at time.Time
}

// stuck holds, by path, the probes that did not open their path in time. A path stays unwatched
// while its open hangs, so that no two opens of it ever pile up, and for probeRetry after.
var stuck sync.Map

// watchable says whether path is a folder or a regular file that opens in time: opening anything
// else to watch it, a named pipe above all, may block for good.
func watchable(path string) bool {
	if v, ok := stuck.Load(path); ok {
		probe := v.(*stuckProbe)
		select {
		case <-probe.done:
			if time.Since(probe.at) < probeRetry {
				return false
			}
			stuck.CompareAndDelete(path, probe)
		default:
			return false
		}
	}
	info, err := os.Stat(path)
	if err != nil || (!info.IsDir() && !info.Mode().IsRegular()) {
		return false
	}
	opened := make(chan bool, 1)
	done := make(chan struct{})
	open := opens
	go func() {
		defer close(done)
		opened <- open(path)
	}()
	timer := time.NewTimer(probeTimeout)
	defer timer.Stop()
	select {
	case ok := <-opened:
		return ok
	case <-timer.C:
		stuck.Store(path, &stuckProbe{done: done, at: time.Now()})
		return false
	}
}
