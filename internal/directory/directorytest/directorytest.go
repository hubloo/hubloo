// Package directorytest is the contract every Disk passes, on directories it makes on the disk of
// the machine.
package directorytest

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/directory"
)

// NewDisk returns the Disk under test, whose home is home.
type NewDisk func(t *testing.T, home string) directory.Disk

// Run runs the contract against the disks newDisk returns.
func Run(t *testing.T, newDisk NewDisk) {
	t.Helper()

	t.Run("lists the directories inside a directory in the byte order of their names", func(t *testing.T) {
		dir := t.TempDir()
		// Distinct whatever the case, for a file system that ignores it.
		mkdirs(t, dir, "beta", "alpha", "Zeta", "10", "with space")
		touch(t, filepath.Join(dir, "notes.txt"))

		got, err := newDisk(t, t.TempDir()).List(t.Context(), dir)

		require.NoError(t, err)
		assert.Equal(t, directory.Listing{Path: dir, Directories: []directory.Directory{
			{Name: "10", Path: filepath.Join(dir, "10")},
			{Name: "Zeta", Path: filepath.Join(dir, "Zeta")},
			{Name: "alpha", Path: filepath.Join(dir, "alpha")},
			{Name: "beta", Path: filepath.Join(dir, "beta")},
			{Name: "with space", Path: filepath.Join(dir, "with space")},
		}}, got)
	})

	t.Run("hides the names that start with a dot", func(t *testing.T) {
		dir := t.TempDir()
		mkdirs(t, dir, ".git", ".config", "visible", "trailing.")

		got, err := newDisk(t, t.TempDir()).List(t.Context(), dir)

		require.NoError(t, err)
		assert.Equal(t, []string{"trailing.", "visible"}, names(got))
	})

	t.Run("follows the links that lead to a directory", func(t *testing.T) {
		dir, elsewhere := t.TempDir(), t.TempDir()
		mkdirs(t, elsewhere, "target")
		touch(t, filepath.Join(elsewhere, "file"))
		link(t, filepath.Join(elsewhere, "target"), filepath.Join(dir, "linked"))
		link(t, filepath.Join(dir, "linked"), filepath.Join(dir, "linked twice"))
		link(t, "target-relative", filepath.Join(elsewhere, "relative"))
		mkdirs(t, elsewhere, "target-relative")
		link(t, filepath.Join(elsewhere, "relative"), filepath.Join(dir, "relative"))
		link(t, filepath.Join(elsewhere, "file"), filepath.Join(dir, "to a file"))
		link(t, filepath.Join(elsewhere, "nothing"), filepath.Join(dir, "broken"))
		link(t, filepath.Join(dir, "loop"), filepath.Join(dir, "loop"))
		link(t, filepath.Join(elsewhere, "target"), filepath.Join(dir, ".hidden"))

		got, err := newDisk(t, t.TempDir()).List(t.Context(), dir)

		require.NoError(t, err)
		assert.Equal(t, []directory.Directory{
			{Name: "linked", Path: filepath.Join(dir, "linked")},
			{Name: "linked twice", Path: filepath.Join(dir, "linked twice")},
			{Name: "relative", Path: filepath.Join(dir, "relative")},
		}, got.Directories)
	})

	t.Run("lists what a link leads to under the path given", func(t *testing.T) {
		dir, elsewhere := t.TempDir(), t.TempDir()
		mkdirs(t, elsewhere, "inside")
		link(t, elsewhere, filepath.Join(dir, "linked"))
		path := filepath.Join(dir, "linked")

		got, err := newDisk(t, t.TempDir()).List(t.Context(), path)

		require.NoError(t, err)
		assert.Equal(t, directory.Listing{Path: path, Directories: []directory.Directory{
			{Name: "inside", Path: filepath.Join(path, "inside")},
		}}, got)
	})

	t.Run("lists the home of the account when the path is empty", func(t *testing.T) {
		home := t.TempDir()
		mkdirs(t, home, "Projects", ".claude")

		got, err := newDisk(t, home).List(t.Context(), "")

		require.NoError(t, err)
		assert.Equal(t, directory.Listing{Path: home, Directories: []directory.Directory{
			{Name: "Projects", Path: filepath.Join(home, "Projects")},
		}}, got)
	})

	t.Run("lists an empty directory", func(t *testing.T) {
		dir := t.TempDir()

		got, err := newDisk(t, t.TempDir()).List(t.Context(), dir)

		require.NoError(t, err)
		assert.Equal(t, dir, got.Path)
		assert.Empty(t, got.Directories)
	})

	t.Run("lists the root", func(t *testing.T) {
		got, err := newDisk(t, t.TempDir()).List(t.Context(), "/")

		require.NoError(t, err)
		assert.Equal(t, "/", got.Path)
		for _, d := range got.Directories {
			assert.Equal(t, "/"+d.Name, d.Path)
		}
	})

	t.Run("refuses a path that is not absolute and clean", func(t *testing.T) {
		dir := t.TempDir()
		mkdirs(t, dir, "sub")
		disk := newDisk(t, t.TempDir())

		for _, path := range []string{
			"sub", "./sub", "~", dir + "/", dir + "//sub", dir + "/./sub", dir + "/sub/..", dir + "/sub/../sub",
			dir + "/a\x00b",
		} {
			_, err := disk.List(t.Context(), path)
			require.ErrorIs(t, err, directory.ErrInvalidPath, "%q", path)
		}
	})

	t.Run("does not find what is not there", func(t *testing.T) {
		dir := t.TempDir()
		touch(t, filepath.Join(dir, "file"))
		link(t, filepath.Join(dir, "nothing"), filepath.Join(dir, "broken"))
		link(t, filepath.Join(dir, "loop"), filepath.Join(dir, "loop"))
		disk := newDisk(t, t.TempDir())

		for _, path := range []string{
			filepath.Join(dir, "missing"), filepath.Join(dir, "missing", "deeper"), filepath.Join(dir, "file", "below"),
			filepath.Join(dir, "broken"), filepath.Join(dir, "loop"),
		} {
			_, err := disk.List(t.Context(), path)
			require.ErrorIs(t, err, directory.ErrNotFound, path)
		}
	})

	t.Run("refuses something else than a directory", func(t *testing.T) {
		dir := t.TempDir()
		touch(t, filepath.Join(dir, "file"))
		link(t, filepath.Join(dir, "file"), filepath.Join(dir, "to a file"))
		disk := newDisk(t, t.TempDir())

		for _, path := range []string{filepath.Join(dir, "file"), filepath.Join(dir, "to a file")} {
			_, err := disk.List(t.Context(), path)
			require.ErrorIs(t, err, directory.ErrNotDirectory, path)
		}
	})

	t.Run("refuses a directory the account may not read", func(t *testing.T) {
		if os.Geteuid() == 0 {
			t.Skip("the superuser reads every directory")
		}
		dir := t.TempDir()
		mkdirs(t, dir, "closed", "shut")
		mkdirs(t, filepath.Join(dir, "shut"), "inside")
		for _, name := range []string{"closed", "shut"} {
			path := filepath.Join(dir, name)
			require.NoError(t, os.Chmod(path, 0o000))
			t.Cleanup(func() { _ = os.Chmod(path, 0o700) }) //nolint:gosec // a directory, which the cleanup of TempDir opens to remove
		}
		disk := newDisk(t, t.TempDir())

		for _, path := range []string{filepath.Join(dir, "closed"), filepath.Join(dir, "shut", "inside")} {
			_, err := disk.List(t.Context(), path)
			require.ErrorIs(t, err, directory.ErrPermissionDenied, path)
		}
	})

	t.Run("stops once its context is done", func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		cancel()

		_, err := newDisk(t, t.TempDir()).List(ctx, t.TempDir())

		require.ErrorIs(t, err, context.Canceled)
	})
}

func mkdirs(t *testing.T, dir string, names ...string) {
	t.Helper()
	for _, name := range names {
		require.NoError(t, os.Mkdir(filepath.Join(dir, name), 0o700))
	}
}

func touch(t *testing.T, path string) {
	t.Helper()
	require.NoError(t, os.WriteFile(path, nil, 0o600))
}

func link(t *testing.T, target, path string) {
	t.Helper()
	require.NoError(t, os.Symlink(target, path))
}

func names(l directory.Listing) []string {
	out := make([]string, 0, len(l.Directories))
	for _, d := range l.Directories {
		out = append(out, d.Name)
	}
	return out
}
