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
)

// hangWatchOpens has the notifier open the paths under dir through an open that hangs until the
// test ends, within a short timeout, and counts them.
func hangWatchOpens(t *testing.T, dir string) *atomic.Int32 {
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
	t.Cleanup(func() {
		once.Do(func() { close(release) })
		probeTimeout, probeRetry, watchOpen = timeout, retry, previous
		forget(dir)
	})
	return &opened
}

func TestAFolderIsWatchedWithoutOpeningItsEntries(t *testing.T) {
	dir := t.TempDir()
	child := filepath.Join(dir, "mount")
	if err := os.Mkdir(child, 0o700); err != nil {
		t.Fatal(err)
	}
	opened := hangWatchOpens(t, child)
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
	opened := hangWatchOpens(t, dir)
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
