package fsnotify

import (
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"golang.org/x/sys/unix"
)

// hangWatchOpens has the notifier open the paths under dir through an open that hangs until the
// test ends or calls the function returned, within a short timeout, and counts them.
func hangWatchOpens(t *testing.T, dir string) (*atomic.Int32, func()) {
	t.Helper()
	timeout, retry, previous := probeTimeout, probeRetry, watchOpen
	release := make(chan struct{})
	var opened atomic.Int32
	probeTimeout, probeRetry = 20*time.Millisecond, time.Hour
	watchOpen = func(path string, mode int, perm uint32) (int, error) {
		if strings.HasPrefix(path, dir) {
			opened.Add(1)
			<-release
		}
		return previous(path, mode, perm)
	}
	var once sync.Once
	unblock := func() { once.Do(func() { close(release) }) }
	t.Cleanup(func() {
		unblock()
		probeTimeout, probeRetry, watchOpen = timeout, retry, previous
		forget(dir)
	})
	return &opened, unblock
}

func TestAFolderIsWatchedWithoutOpeningItsEntries(t *testing.T) {
	dir := t.TempDir()
	child := filepath.Join(dir, "mount")
	if err := os.Mkdir(child, 0o700); err != nil {
		t.Fatal(err)
	}
	opened, _ := hangWatchOpens(t, child)
	w := NewWithOptions(still{}, zerolog.Nop(), Options{Debounce: 10 * time.Millisecond, Refresh: time.Hour})
	t.Cleanup(func() { _ = w.Close() })

	within(t, "Watch", func() {
		if _, err := w.Watch(t.Context(), dir); err != nil {
			t.Errorf("watch: %v", err)
		}
	})
	if err := os.WriteFile(filepath.Join(dir, "new"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	time.Sleep(50 * time.Millisecond)
	within(t, "Close", func() { _ = w.Close() })

	if got := opened.Load(); got != 0 {
		t.Errorf("opened an entry of the folder %d times", got)
	}
}

func TestAWatchThatDoesNotOpenInTimeHoldsBackNothing(t *testing.T) {
	dir := t.TempDir()
	other := t.TempDir()
	opened, _ := hangWatchOpens(t, dir)
	w := NewWithOptions(still{}, zerolog.Nop(), Options{Debounce: 10 * time.Millisecond, Refresh: time.Hour})
	t.Cleanup(func() { _ = w.Close() })

	within(t, "Watch", func() { _, _ = w.Watch(t.Context(), dir) })
	within(t, "Watch of another folder", func() { _, _ = w.Watch(t.Context(), other) })
	w.Poke(dir)
	time.Sleep(50 * time.Millisecond)
	within(t, "Unwatch", func() { w.Unwatch(dir) })
	within(t, "Close", func() { _ = w.Close() })

	if got := opened.Load(); got != 1 {
		t.Errorf("opened %d times, want once while the first open hangs", got)
	}
}

// startNotifier returns a notifier closed when the test ends, whose events are read by the test
// until then.
func startNotifier(t *testing.T) *notifier {
	t.Helper()
	n, err := newNotifier(zerolog.Nop())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		go func() {
			for range n.events() {
			}
		}()
		n.close()
	})
	return n
}

// nextEvent waits for the next event of path, and fails the test unless it comes within a second.
func nextEvent(t *testing.T, n *notifier, path string) event {
	t.Helper()
	timeout := time.After(time.Second)
	for {
		select {
		case ev := <-n.events():
			if ev.path == path {
				return ev
			}
		case <-timeout:
			t.Fatalf("no event of %s", path)
			return event{}
		}
	}
}

func TestAPathRemovedIsWatchedAgainOnceCreatedAgain(t *testing.T) {
	path := filepath.Join(t.TempDir(), "heads")
	if err := os.Mkdir(path, 0o700); err != nil {
		t.Fatal(err)
	}
	n := startNotifier(t)
	if err := n.add(path); err != nil {
		t.Fatal(err)
	}

	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if ev := nextEvent(t, n, path); !ev.gone {
		t.Fatalf("event %+v, want the path gone", ev)
	}
	if err := os.Mkdir(path, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := n.add(path); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(path, "main"), nil, 0o600); err != nil {
		t.Fatal(err)
	}

	if ev := nextEvent(t, n, path); ev.gone {
		t.Errorf("event %+v, want an entry added", ev)
	}
}

func TestAnAddThatEndsAfterCloseWatchesNothing(t *testing.T) {
	dir := t.TempDir()
	_, unblock := hangWatchOpens(t, dir)
	n, err := newNotifier(zerolog.Nop())
	if err != nil {
		t.Fatal(err)
	}
	added := make(chan error, 1)
	go func() { added <- n.add(dir) }()
	time.Sleep(20 * time.Millisecond)
	n.close()
	// The descriptors the notifier closed are given to the next files opened: a kqueue of
	// someone else takes the number of its own.
	for range 3 {
		kq, err := unix.Kqueue()
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = unix.Close(kq) })
	}

	unblock()
	if err := <-added; err == nil {
		t.Error("an add after close succeeded")
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	if len(n.fds) != 0 || len(n.paths) != 0 {
		t.Errorf("watches %v after close", n.fds)
	}
}
