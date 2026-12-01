package fsnotify

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/internal/workspace"
)

// still is a GitRepository whose folders are outside any repository.
type still struct{ workspace.GitRepository }

func (still) State(context.Context, string) (workspace.State, error) {
	return workspace.State{}, nil
}

// hangStats has the watcher stat the paths under dir through a stat that hangs until the test
// ends, within a short timeout, and counts the stats of dir itself.
func hangStats(t *testing.T, dir string) *atomic.Int32 {
	t.Helper()
	timeout, retry, previous := probeTimeout, probeRetry, stat
	release := make(chan struct{})
	var calls atomic.Int32
	probeTimeout, probeRetry = 20*time.Millisecond, time.Hour
	stat = func(path string) (os.FileInfo, error) {
		if path == dir {
			calls.Add(1)
		}
		if strings.HasPrefix(path, dir) {
			<-release
		}
		return previous(path)
	}
	var once sync.Once
	t.Cleanup(func() {
		once.Do(func() { close(release) })
		probeTimeout, probeRetry, stat = timeout, retry, previous
		forget(dir)
	})
	return &calls
}

// within fails the test unless fn returns within a second.
func within(t *testing.T, what string, fn func()) {
	t.Helper()
	done := make(chan struct{})
	go func() {
		defer close(done)
		fn()
	}()
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatalf("%s waits for a stat that hangs", what)
	}
}

func TestAStatThatHangsHoldsBackNothing(t *testing.T) {
	dir := t.TempDir()
	other := t.TempDir()
	calls := hangStats(t, dir)
	w := NewWithOptions(still{}, zerolog.Nop(), Options{Debounce: 10 * time.Millisecond, Refresh: time.Hour})
	t.Cleanup(func() { _ = w.Close() })

	within(t, "Watch", func() {
		if _, err := w.Watch(t.Context(), dir); err != nil {
			t.Errorf("watch: %v", err)
		}
	})
	within(t, "Watch of another folder", func() {
		if _, err := w.Watch(t.Context(), other); err != nil {
			t.Errorf("watch another folder: %v", err)
		}
	})
	w.Poke(dir)
	time.Sleep(50 * time.Millisecond)
	within(t, "Unwatch", func() { w.Unwatch(dir) })
	within(t, "Close", func() { _ = w.Close() })

	if got := calls.Load(); got != 1 {
		t.Errorf("stat %d times, want once while the first stat hangs", got)
	}
}

func TestWatchReturnsOnceItsContextEnds(t *testing.T) {
	dir := t.TempDir()
	hangStats(t, dir)
	probeTimeout = time.Hour
	w := NewWithOptions(still{}, zerolog.Nop(), Options{Debounce: 10 * time.Millisecond, Refresh: time.Hour})
	t.Cleanup(func() { _ = w.Close() })
	ctx, cancel := context.WithTimeout(t.Context(), 50*time.Millisecond)
	defer cancel()

	within(t, "Watch", func() { _, _ = w.Watch(ctx, dir) })
	within(t, "Close", func() { _ = w.Close() })
}

func TestAPathWhoseCallEndedWithItsContextIsTriedAgainOnceTheCallReturns(t *testing.T) {
	path := filepath.Join(t.TempDir(), "x")
	t.Cleanup(func() { forget(path) })
	release := make(chan struct{})
	ended, cancel := context.WithCancel(t.Context())
	cancel()
	if _, ok := bounded(ended, "test", path, func() bool { return true }); ok {
		t.Fatal("a call answered once its context ended")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Millisecond)
	defer cancel()

	if _, ok := bounded(ctx, "test", path, func() bool { <-release; return true }); ok {
		t.Fatal("a call that hangs answered")
	}
	running := stuckOn("test", path)
	if running == nil {
		t.Fatal("the call running is not remembered")
	}
	close(release)
	<-running.done

	got, ok := bounded(t.Context(), "test", path, func() bool { return false })
	if !ok || got {
		t.Errorf("a path whose call ended with its context answered %v, %v; want a new call", got, ok)
	}
}

func TestCallsOnAPathJoinTheCallRunning(t *testing.T) {
	path := filepath.Join(t.TempDir(), "x")
	t.Cleanup(func() { forget(path) })
	release := make(chan struct{})
	var made atomic.Int32
	call := func() int {
		made.Add(1)
		<-release
		return 7
	}
	var all sync.WaitGroup
	results := make(chan int, 3)
	for range 3 {
		all.Go(func() {
			if v, ok := bounded(t.Context(), "test", path, call); ok {
				results <- v
			}
		})
	}
	time.Sleep(5 * time.Millisecond)
	close(release)
	all.Wait()
	close(results)

	n := 0
	for v := range results {
		n++
		if v != 7 {
			t.Errorf("answered %d, want the answer of the call running", v)
		}
	}
	if n != 3 || made.Load() != 1 {
		t.Errorf("%d answers of %d calls, want 3 answers of one call", n, made.Load())
	}
	// The call is forgotten just after its answer reaches the waiters.
	assert.Eventually(t, func() bool { return stuckOn("test", path) == nil },
		time.Second, time.Millisecond, "a call that answered in time is still remembered")
}

func TestAPathStuckOnOneCallIsStillOpenToAnother(t *testing.T) {
	path := filepath.Join(t.TempDir(), "x")
	t.Cleanup(func() { forget(path) })
	timeout := probeTimeout
	probeTimeout = 10 * time.Millisecond
	t.Cleanup(func() { probeTimeout = timeout })
	release := make(chan struct{})
	defer close(release)
	if _, ok := bounded(t.Context(), "parent", path, func() bool { <-release; return true }); ok {
		t.Fatal("a call that hangs answered")
	}

	if got, ok := bounded(t.Context(), "stat", path, func() bool { return true }); !ok || !got {
		t.Error("a stat of a path waits for another call that hangs on it")
	}
}
