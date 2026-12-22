package taskservice_test

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskservice"
)

func TestTheOtherFoldersOfAChat(t *testing.T) {
	root, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	at := func(name string) string { return filepath.Join(root, name) }
	for _, name := range []string{"api/routes", "app", "site", "api-docs"} {
		require.NoError(t, os.MkdirAll(at(name), 0o700))
	}
	require.NoError(t, os.Symlink(at("app"), at("link")))
	about := func(id, parent string, names ...string) *hubloov1.Task {
		it := &hubloov1.Task{Id: id, ParentId: parent}
		for _, name := range names {
			it.Folders = append(it.Folders, &hubloov1.TaskFolder{Name: name, Path: at(name)})
		}
		return it
	}
	tree := task.NewTree([]*hubloov1.Task{
		about("top", "", "site"), about("dev", "top", "app", "api"), about("rows", "dev", "api"), about("page", "dev"),
		about("deep", "page", "link", "gone", "api-docs", "api/routes"), about("design", "top", "site"),
	})
	for name, c := range map[string]struct {
		chat *hubloov1.Session
		want []string
	}{
		"those of its task and under it": {&hubloov1.Session{TaskId: "dev", Cwd: at("api")}, []string{at("app"), at("api-docs")}},
		"in a worksite, never the folder it was prepared from": {
			&hubloov1.Session{TaskId: "dev", Cwd: at("api"), Worksite: &hubloov1.Worksite{Dir: "/envs/api"}}, []string{at("app"), at("api-docs")},
		},
		"from a folder the task does not touch": {
			&hubloov1.Session{TaskId: "dev", Cwd: "/work"}, []string{at("app"), at("api"), at("api-docs"), at("api/routes")},
		},
		"never one that holds the folder its agent works in": {&hubloov1.Session{TaskId: "rows", Cwd: at("api/routes")}, nil},
		"one that holds it, from a worksite": {
			&hubloov1.Session{TaskId: "rows", Cwd: at("api/routes"), Worksite: &hubloov1.Worksite{Dir: "/envs/api/routes"}}, []string{at("api")},
		},
		"from one that holds them all": {&hubloov1.Session{TaskId: "top", Cwd: root}, nil},
		"none for a task with one":     {&hubloov1.Session{TaskId: "rows", Cwd: at("api")}, nil},
		"none for a task that is gone": {&hubloov1.Session{TaskId: "tsk_gone", Cwd: at("api")}, nil},
	} {
		assert.Equal(t, c.want, taskservice.OtherFolders(t.Context(), tree, c.chat), name)
	}
}
