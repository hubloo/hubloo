package e2e_test

import (
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// The app browses the disk of the machine from the home of the account of the service down.
func TestTheDirectoriesOfTheDiskAreBrowsedFromTheHome(t *testing.T) {
	h := newHarness(t)
	h.cfg.HomeDir = t.TempDir()
	require.NoError(t, os.MkdirAll(filepath.Join(h.cfg.HomeDir, "Projects", "shop"), 0o700))
	require.NoError(t, os.Mkdir(filepath.Join(h.cfg.HomeDir, ".claude"), 0o700))
	h.start()

	var home, projects hubloov1.ListDirectoriesResponse
	h.call(http.MethodGet, "/v1/directories", nil, &home)
	require.Len(t, home.GetDirectories(), 1)
	h.call(http.MethodGet, "/v1/directories?path="+url.QueryEscape(home.GetDirectories()[0].GetPath()), nil, &projects)

	assert.Equal(t, h.cfg.HomeDir, home.GetPath())
	assert.Equal(t, "Projects", home.GetDirectories()[0].GetName())
	require.Len(t, projects.GetDirectories(), 1)
	assert.Equal(t, filepath.Join(h.cfg.HomeDir, "Projects", "shop"), projects.GetDirectories()[0].GetPath())
}
