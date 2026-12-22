package session_test

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/session"
)

func TestResolveFolderFollowsTheSymbolicLinks(t *testing.T) {
	target, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	link := filepath.Join(t.TempDir(), "link")
	require.NoError(t, os.Symlink(target, link))

	assert.Equal(t, target, session.ResolveFolder(link))
	assert.Equal(t, target, session.ResolveFolder(link+"/"))
	assert.Equal(t, "/gone/folder", session.ResolveFolder("/gone//folder/"), "a folder gone is kept as given")
	assert.Empty(t, session.ResolveFolder(""), "no folder stays none")
	resolved, ok := session.ResolveFolderWithin(t.Context(), link, session.FolderTimeout)
	assert.True(t, ok)
	assert.Equal(t, target, resolved)
}

func TestFindFolderLeavesOutWhatIsNoFolder(t *testing.T) {
	target, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	link, file := filepath.Join(t.TempDir(), "link"), filepath.Join(target, "file")
	require.NoError(t, os.Symlink(target, link))
	require.NoError(t, os.WriteFile(file, nil, 0o600))

	found, ok := session.FindFolder(t.Context(), link)

	assert.True(t, ok)
	assert.Equal(t, target, found)
	for _, none := range []string{"", file, filepath.Join(target, "gone")} {
		_, ok := session.FindFolder(t.Context(), none)
		assert.False(t, ok, none)
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	_, ok = session.FindFolder(ctx, target)
	assert.False(t, ok, "nobody waits for the answer")
}
