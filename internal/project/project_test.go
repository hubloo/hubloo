package project_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/workspace"
)

func TestOf(t *testing.T) {
	t.Parallel()
	cases := map[string]struct {
		state workspace.State
		want  *hubloov1.Project
	}{
		"a remote names the project": {
			state: workspace.State{IsRepo: true, Root: "/work/api", CommonDir: "/work/api/.git", Remote: "github.com/hubloo/api"},
			want:  &hubloov1.Project{Name: "api", Remote: "github.com/hubloo/api", Folder: "/work/api"},
		},
		"the name keeps the case of the URL the identity lowercases": {
			state: workspace.State{IsRepo: true, Root: "/work/repoa", CommonDir: "/work/repoa/.git", Remote: "github.com/acme/repoa", RemoteName: "RepoA"},
			want:  &hubloov1.Project{Name: "RepoA", Remote: "github.com/acme/repoa", Folder: "/work/repoa"},
		},
		"a linked worktree belongs to its main working tree": {
			state: workspace.State{IsRepo: true, Root: "/work/api-feat", CommonDir: "/work/api/.git", Remote: "github.com/hubloo/api", Worktree: "api-feat"},
			want:  &hubloov1.Project{Name: "api", Remote: "github.com/hubloo/api", Folder: "/work/api"},
		},
		"a repository without a remote is local": {
			state: workspace.State{IsRepo: true, Root: "/work/notes", CommonDir: "/work/notes/.git"},
			want:  &hubloov1.Project{Name: "notes", Folder: "/work/notes"},
		},
		"a worktree of a bare repository keeps its own folder": {
			state: workspace.State{IsRepo: true, Root: "/work/tree", CommonDir: "/srv/repo.git"},
			want:  &hubloov1.Project{Name: "tree", Folder: "/work/tree"},
		},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			got, ok := project.Of(tc.state)

			assert.True(t, ok)
			assert.True(t, proto.Equal(tc.want, got), "want %v, got %v", tc.want, got)
		})
	}
}

func TestRecased(t *testing.T) {
	t.Parallel()
	assert.True(t, project.Recased("repoa", "RepoA"))
	assert.False(t, project.Recased("RepoA", "repoa"), "never back to lower case")
	assert.False(t, project.Recased("RepoA", "REPOA"), "a name in another case stays")
	assert.False(t, project.Recased("repoa", "repoa"))
	assert.False(t, project.Recased("repoa", "RepoB"))
}

func TestAFolderOutsideARepositoryHasNoProject(t *testing.T) {
	t.Parallel()
	got, ok := project.Of(workspace.State{})

	assert.False(t, ok)
	assert.Nil(t, got)
}
