package fsnotify

import (
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"golang.org/x/sys/unix"
)

func TestOnlyFoldersAndRegularFilesAreWatched(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "file")
	if err := os.WriteFile(file, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	pipe := filepath.Join(dir, "pipe")
	if err := unix.Mkfifo(pipe, 0o600); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(dir, "link")
	if err := os.Symlink(file, link); err != nil {
		t.Fatal(err)
	}
	cases := map[string]bool{dir: true, file: true, pipe: false, link: true, filepath.Join(dir, "gone"): false}
	for path, want := range cases {
		if got := watchable(t.Context(), path); got != want {
			t.Errorf("watchable(%q) = %v, want %v", filepath.Base(path), got, want)
		}
	}
}

// hangOpens has the probes open paths through an open that hangs until the function it returns is
// called, within a short timeout, and counts the opens. A test that calls it runs in a synctest
// bubble: the timeout then passes only once every call of the test waits, so it gives up on the
// open that hangs alone, never on a stat or an open a busy machine is slow to run.
func hangOpens(t *testing.T) (*atomic.Int32, func()) {
	t.Helper()
	timeout, retry, open := probeTimeout, probeRetry, opens
	release := make(chan struct{})
	var calls atomic.Int32
	probeTimeout, probeRetry = 10*time.Millisecond, time.Hour
	opens = func(string) bool {
		calls.Add(1)
		<-release
		return true
	}
	var once sync.Once
	unblock := func() { once.Do(func() { close(release) }) }
	t.Cleanup(func() {
		unblock()
		probeTimeout, probeRetry, opens = timeout, retry, open
	})
	return &calls, unblock
}

// forget drops every call remembered on a path under dir.
func forget(dir string) {
	calls.Range(func(k, _ any) bool {
		if strings.HasPrefix(k.(callKey).path, dir) {
			calls.Delete(k)
		}
		return true
	})
}

// stuckOn returns the call op remembered on path, nil when there is none.
func stuckOn(op, path string) *fsCall {
	v, ok := calls.Load(callKey{op, path})
	if !ok {
		return nil
	}
	return v.(*fsCall)
}

func TestAPathThatDoesNotOpenInTimeIsRemembered(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		dir := t.TempDir()
		t.Cleanup(func() { forget(dir) })
		opened, _ := hangOpens(t)

		if watchable(t.Context(), dir) {
			t.Fatal("a path whose open hangs is watched")
		}
		if stuckOn("open", dir) == nil {
			t.Fatal("the path whose open hangs is not remembered")
		}
		probeRetry = 0
		if watchable(t.Context(), dir) {
			t.Error("a path whose open still hangs is watched")
		}
		if got := opened.Load(); got != 1 {
			t.Errorf("opened %d times, want once while the first open hangs", got)
		}
	})
}

func TestAPathThatStuckIsProbedAgainOnceItsOpenEndedAndTimePassed(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		dir := t.TempDir()
		t.Cleanup(func() { forget(dir) })
		opened, unblock := hangOpens(t)
		if watchable(t.Context(), dir) {
			t.Fatal("a path whose open hangs is watched")
		}
		unblock()
		<-stuckOn("open", dir).done

		if watchable(t.Context(), dir) {
			t.Error("a path that stuck is probed again before its retry")
		}
		probeRetry = 0
		if !watchable(t.Context(), dir) {
			t.Error("a path that stuck is not probed again after its retry")
		}
		if got := opened.Load(); got != 2 {
			t.Errorf("opened %d times, want twice", got)
		}
		if stuckOn("open", dir) != nil {
			t.Error("a path that opened is still remembered as stuck")
		}
	})
}
