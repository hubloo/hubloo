package osfs_test

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/datadir"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/task/osfs"
	"github.com/hubloo/hubloo/internal/task/tasktest"
)

func TestContract(t *testing.T) {
	tasktest.RunFiles(t, func(t *testing.T) task.Files { return osfs.New(filepath.Join(t.TempDir(), "artefacts")) })
}

func TestTheFoldersAreForTheirOwnerOnly(t *testing.T) {
	root := filepath.Join(t.TempDir(), "artefacts")
	files := osfs.New(root)

	written, err := files.Write(t.Context(), "tsk_1", "a.txt", strings.NewReader("a"))

	require.NoError(t, err)
	for _, dir := range []string{root, filepath.Dir(files.Path(written.Name))} {
		info, err := os.Stat(dir)
		require.NoError(t, err)
		assert.Equal(t, os.FileMode(0o700), info.Mode().Perm())
	}
}

func TestTheSweepLeavesWhatItDidNotMake(t *testing.T) {
	root := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(root, "note"), nil, 0o600))
	require.NoError(t, os.MkdirAll(filepath.Join(root, "task", "folder"), 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(root, "task", "half.mov.partial"), nil, 0o600))

	removed, err := osfs.New(root).Sweep(t.Context(), nil)

	require.NoError(t, err)
	assert.Equal(t, 1, removed)
	assert.FileExists(t, filepath.Join(root, "note"))
	assert.DirExists(t, filepath.Join(root, "task", "folder"))
}

func TestFailuresOfTheDiskAreReturned(t *testing.T) {
	file := filepath.Join(t.TempDir(), "file")
	require.NoError(t, os.WriteFile(file, nil, 0o600))
	files := osfs.New(file)

	_, err := files.Write(t.Context(), "tsk_1", "a.txt", strings.NewReader("a"))
	require.ErrorContains(t, err, "make the folder of a task")
	_, err = files.Sweep(t.Context(), nil)
	require.ErrorContains(t, err, "list the files")
	require.ErrorContains(t, files.Remove("a"), "remove a file")
}

func TestModuleHoldsTheFilesInTheDataDirectory(t *testing.T) {
	var files task.Files
	fxtest.New(t, fx.Supply(datadir.Lock{Dir: "/data"}), osfs.Module, fx.Populate(&files)).RequireStart().RequireStop()

	assert.Equal(t, filepath.Join("/data", osfs.Folder, "a.txt"), files.Path("a.txt"))
}
