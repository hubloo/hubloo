package userenv_test

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/userenv"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// installed writes an executable named tool in the folder of dir named folder, and returns it.
func installed(t *testing.T, dir, folder string) string {
	t.Helper()
	bin := filepath.Join(dir, folder)
	require.NoError(t, os.MkdirAll(bin, 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(bin, "tool"), []byte("#!/bin/sh\n"), 0o700)) //nolint:gosec // an executable
	return bin
}

func TestFindInstalledLooksInThePathThenWhereGoInstallPutsIt(t *testing.T) {
	t.Parallel()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	inPath := installed(t, dir, "path")
	gobin := installed(t, dir, "gobin")
	gopath := filepath.Dir(installed(t, dir, "gopath/bin"))
	home := filepath.Dir(filepath.Dir(installed(t, dir, "home/go/bin")))
	sys := system.New()

	for _, tc := range []struct {
		environ []string
		want    string
	}{
		{[]string{"PATH=relative:" + inPath, "GOBIN=" + gobin}, filepath.Join(inPath, "tool")},
		{[]string{"PATH=/nowhere", "GOBIN=" + gobin, "GOPATH=" + gopath}, filepath.Join(gobin, "tool")},
		{[]string{"PATH=/nowhere", "GOPATH=/nowhere" + string(filepath.ListSeparator) + gopath}, filepath.Join(gopath, "bin", "tool")},
		{[]string{"PATH=/nowhere"}, filepath.Join(home, "go", "bin", "tool")},
	} {
		got, found := userenv.FindInstalled(sys, tc.environ, home, "tool")
		assert.True(t, found, tc.environ)
		assert.Equal(t, tc.want, got, tc.environ)
	}
	_, found := userenv.FindInstalled(sys, []string{"PATH=" + inPath}, "", "other")
	assert.False(t, found)
}

func TestFindInstalledResolvesLinksAndSkipsWhatCannotRun(t *testing.T) {
	t.Parallel()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	target := installed(t, dir, "real")
	links := filepath.Join(dir, "links")
	require.NoError(t, os.Mkdir(links, 0o700))
	require.NoError(t, os.Symlink(filepath.Join(target, "tool"), filepath.Join(links, "tool")))
	plain := filepath.Join(dir, "plain")
	require.NoError(t, os.Mkdir(plain, 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(plain, "tool"), nil, 0o600))

	got, found := userenv.FindInstalled(system.New(), []string{"PATH=" + plain + ":" + links}, "", "tool")

	assert.True(t, found)
	assert.Equal(t, filepath.Join(target, "tool"), got)
}
