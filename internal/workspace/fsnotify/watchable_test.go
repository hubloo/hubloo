package fsnotify

import (
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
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
		if got := watchable(path); got != want {
			t.Errorf("watchable(%q) = %v, want %v", filepath.Base(path), got, want)
		}
	}
}

// hangOpens has the probes open paths through an open that hangs until the function it returns is
// called, within a short timeout, and counts the opens.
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

func TestAPathThatDoesNotOpenInTimeIsRemembered(t *testing.T) {
	dir := t.TempDir()
	t.Cleanup(func() { stuck.Delete(dir) })
	calls, _ := hangOpens(t)

	if watchable(dir) {
		t.Fatal("a path whose open hangs is watched")
	}
	if _, ok := stuck.Load(dir); !ok {
		t.Fatal("the path whose open hangs is not remembered")
	}
	probeRetry = 0
	if watchable(dir) {
		t.Error("a path whose open still hangs is watched")
	}
	if got := calls.Load(); got != 1 {
		t.Errorf("opened %d times, want once while the first open hangs", got)
	}
}

func TestAPathThatStuckIsProbedAgainOnceItsOpenEndedAndTimePassed(t *testing.T) {
	dir := t.TempDir()
	t.Cleanup(func() { stuck.Delete(dir) })
	calls, unblock := hangOpens(t)
	if watchable(dir) {
		t.Fatal("a path whose open hangs is watched")
	}
	unblock()
	v, _ := stuck.Load(dir)
	<-v.(*stuckProbe).done

	if watchable(dir) {
		t.Error("a path that stuck is probed again before its retry")
	}
	probeRetry = 0
	if !watchable(dir) {
		t.Error("a path that stuck is not probed again after its retry")
	}
	if got := calls.Load(); got != 2 {
		t.Errorf("opened %d times, want twice", got)
	}
	if _, ok := stuck.Load(dir); ok {
		t.Error("a path that opened is still remembered as stuck")
	}
}
