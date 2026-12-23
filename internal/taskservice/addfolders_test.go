package taskservice_test

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/task/osfs"
	"github.com/hubloo/hubloo/internal/taskservice"
	worksitemocks "github.com/hubloo/hubloo/internal/worksite/mocks"
	"github.com/hubloo/hubloo/internal/workspace/gitcli"
	"github.com/hubloo/hubloo/internal/workspace/workspacetest"
)

func pathsOf(folders []*hubloov1.TaskFolder) []string {
	paths := make([]string, len(folders))
	for i, f := range folders {
		paths[i] = f.GetPath()
	}
	return paths
}

func TestAFolderLeftOutSaysWhyAndKeepsNoneOfTheOthersOut(t *testing.T) {
	clone := func(remote string) *workspacetest.Repo {
		repo := workspacetest.NewRepo(t)
		repo.Commit("apps/mac/README.md", "hello\n", "start")
		repo.Git("remote", "add", "origin", remote)
		return repo
	}
	api, app := clone("git@github.com:hubloo/api.git"), clone("https://github.com/hubloo/app.git")
	plain := workspacetest.Dir(t)
	at := func(name string) string { return filepath.Join(plain, name) }
	api.Git("worktree", "add", "--quiet", "-b", "fix", at("api-fix"))
	require.NoError(t, os.Symlink(app.Dir, at("link")))
	require.NoError(t, os.Symlink(at("api-fix"), at("fix")))
	h := plant(t)
	agents := taskservice.NewAgents(h.store, h.bus, osfs.New(h.root),
		project.NewFolderInspector(gitcli.New(zerolog.Nop()), worksitemocks.NewSites(t)), zerolog.Nop())

	added, err := agents.AddFolders(t.Context(), h.as(h.top, panel), "", []string{
		at("gone"), api.Dir, plain, at("api-fix"), at("fix"), "work/api", at("link"), app.Dir, filepath.Join(app.Dir, "apps", "mac"),
	})

	require.NoError(t, err)
	assert.Equal(t, []string{
		`there is no folder at "` + at("gone") + `"`,
		`"` + plain + `" is in no git repository`,
		`"` + at("api-fix") + `" is in a linked worktree: name the clone it was made from`,
		`"` + at("fix") + `" is in a linked worktree: name the clone it was made from`,
		`"work/api" is not an absolute path: name a folder by its whole path`,
		`"` + at("link") + `" leads to "` + app.Dir + `": name that folder itself`,
	}, added.LeftOut)
	assert.Empty(t, added.Held)
	held := h.page(h.top).GetTask().GetFolders()
	require.Len(t, held, 3)
	for i, want := range []*hubloov1.TaskFolder{
		{Name: filepath.Base(api.Dir), Path: api.Dir, Remote: "github.com/hubloo/api"},
		{Name: filepath.Base(app.Dir), Path: app.Dir, Remote: "github.com/hubloo/app"},
		{Name: "mac", Path: filepath.Join(app.Dir, "apps", "mac"), Remote: "github.com/hubloo/app", Place: "apps/mac"},
	} {
		assert.True(t, proto.Equal(want, held[i]), "%v", held[i])
		assert.True(t, proto.Equal(want, added.Added[i]), "%v", added.Added[i])
	}
}

func TestAddingFoldersKeepsThoseTheTaskHas(t *testing.T) {
	h := plant(t)
	by := h.as(h.top, panel)
	mine := &hubloov1.TaskFolder{Name: "Notes", Path: "/work/notes"}
	known := &hubloov1.TaskFolder{Name: "The API", Path: "/work/api", Remote: "github.com/hubloo/api"}
	h.gives(h.top, mine)
	h.gives(h.model, known)
	h.changes()
	adds := func(paths ...string) *taskservice.FoldersAdded {
		t.Helper()
		added, err := h.agents.AddFolders(t.Context(), by, "", paths)
		require.NoError(t, err)
		assert.Equal(t, h.top, added.Task.GetId())
		return added
	}

	added := adds("/work/link", "/work/api/", "/work/notes", "/work/app/web")

	assert.Equal(t, []string{"/work/api", "/work/app/web"}, pathsOf(added.Added), "each once")
	assert.True(t, proto.Equal(known, added.Added[0]), "as the user named it")
	assert.Equal(t, []string{"/work/notes"}, pathsOf(added.Held))
	assert.Empty(t, added.LeftOut)
	assert.Equal(t, []string{"/work/notes", "/work/api", "/work/app/web"}, pathsOf(h.page(h.top).GetTask().GetFolders()))
	assert.Contains(t, h.changes(), h.top)

	added = adds("/work/api", "/work/gone")

	assert.Empty(t, added.Added)
	assert.Equal(t, []string{"/work/api"}, pathsOf(added.Held))
	assert.Len(t, added.LeftOut, 1)
	assert.Empty(t, h.changes(), "nothing changed")
}

func TestASubtaskWithoutSubtasksIsAddedOneFolderAtMost(t *testing.T) {
	h := plant(t)
	by := h.as(h.top, panel)

	_, err := h.agents.AddFolders(t.Context(), by, h.design, []string{"/work/api", "/work/app/mac"})
	refuses(t, err, `"Design" has no sub-tasks: it takes one folder at most. Add them to the task above it, "Share a ride" (`+h.top+`)`)
	assert.Empty(t, h.page(h.design).GetTask().GetFolders())

	added, err := h.agents.AddFolders(t.Context(), by, h.design, []string{"/work/api"})
	require.NoError(t, err)
	assert.Equal(t, []string{"/work/api"}, pathsOf(added.Task.GetFolders()))
	_, err = h.agents.AddFolders(t.Context(), by, h.dev, []string{"/work/api", "/work/app/mac"})
	require.NoError(t, err, "one that has sub-tasks takes several")
}

func TestAFolderThatCannotBeReadIsLeftOut(t *testing.T) {
	h := plant(t)
	by := h.as(h.top, panel)

	added, err := h.agents.AddFolders(t.Context(), by, "", []string{"/asleep", "/work/api"})

	require.NoError(t, err)
	assert.Equal(t, []string{`"/asleep" could not be read`}, added.LeftOut)
	assert.Equal(t, []string{"/work/api"}, pathsOf(added.Added))
	assert.Contains(t, h.logs.String(), "git took too long")

	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	_, err = h.agents.AddFolders(ctx, by, "", []string{"/asleep"})
	require.ErrorIs(t, err, context.Canceled)
}

func TestFoldersAreAddedInTheTreeOfTheChatAlone(t *testing.T) {
	h := plant(t)
	by := h.as(h.dev, panel)
	h.changes()

	_, err := h.agents.AddFolders(t.Context(), by, h.other, []string{"/work/api"})
	refuses(t, err, "there is no task")
	_, err = h.agents.AddFolders(t.Context(), by, "", nil)
	refuses(t, err, "no folder was given")

	assert.Empty(t, h.changes())
}
