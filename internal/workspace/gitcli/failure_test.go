package gitcli

import (
	"context"
	"io/fs"
	"path/filepath"
	"syscall"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/workspace"
)

func TestAFolderDeletedWhileGitStartsIsNotFoundRatherThanGit(t *testing.T) {
	t.Parallel()
	g := &gitCLI{binary: "git", timeout: DefaultTimeout, log: zerolog.Nop()}
	ctx := context.Background()
	// What macOS reports when the folder of the child is gone by the time it changes into it.
	started := &fs.PathError{Op: "fork/exec", Path: "/usr/bin/git", Err: syscall.ENOENT}
	args := []string{"status"}

	gone := g.failure(ctx, ctx, filepath.Join(t.TempDir(), "gone"), args, started, "")
	missingGit := g.failure(ctx, ctx, t.TempDir(), args, started, "")

	require.ErrorIs(t, gone, workspace.ErrDirectoryNotFound)
	require.NotErrorIs(t, gone, workspace.ErrGitNotFound)
	require.ErrorIs(t, missingGit, workspace.ErrGitNotFound)
}
