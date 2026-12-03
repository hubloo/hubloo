package directory_test

import (
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/directory"
)

func TestCheckPathTakesAnAbsoluteAndCleanPath(t *testing.T) {
	for _, path := range []string{"/", "/Users", "/Users/ada/Projects", "/Users/ada/my projects", "/a.b/..c"} {
		require.NoError(t, directory.CheckPath(path), path)
	}
}

func TestCheckPathRefusesAnyOtherPath(t *testing.T) {
	for _, path := range []string{
		"", "Users", "./Users", "~/Projects", "/Users/", "/Users//ada", "/Users/./ada", "/Users/../etc",
		"/Users/ada/..", "/Users/a\x00b",
	} {
		require.ErrorIs(t, directory.CheckPath(path), directory.ErrInvalidPath, "%q", path)
	}
}
