package fsnotify

import (
	"os"
	"path/filepath"
	"testing"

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

func TestAPathThatStuckOnceIsNeverProbedAgain(t *testing.T) {
	dir := t.TempDir()
	stuck.Store(dir, true)
	t.Cleanup(func() { stuck.Delete(dir) })
	if watchable(dir) {
		t.Error("a path that stuck once is watched")
	}
}
