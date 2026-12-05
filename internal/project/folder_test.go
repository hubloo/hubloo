package project_test

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/worksite"
	worksitemocks "github.com/hubloo/hubloo/internal/worksite/mocks"
	"github.com/hubloo/hubloo/internal/workspace"
	"github.com/hubloo/hubloo/internal/workspace/gitcli"
	workspacemocks "github.com/hubloo/hubloo/internal/workspace/mocks"
	"github.com/hubloo/hubloo/internal/workspace/workspacetest"
)

func TestInspectTellsWhereAFolderLiesInItsRepository(t *testing.T) {
	t.Parallel()
	repo := workspacetest.NewRepo(t)
	repo.Commit("apps/mac/README.md", "hello\n", "start")
	repo.Git("remote", "add", "origin", "https://x-access-token:ghp_secret@github.com/Hubloo/Api.git")
	worktree := filepath.Join(workspacetest.Dir(t), "wt-feat")
	repo.Git("worktree", "add", "--quiet", "-b", "feat", worktree)
	plain := workspacetest.Dir(t)
	inspector := project.NewFolderInspector(gitcli.New(zerolog.Nop()), worksitemocks.NewSites(t))

	cases := map[string]struct {
		folder string
		want   *hubloov1.InspectFolderResponse
	}{
		"the top of the main working tree": {
			folder: repo.Dir,
			want: &hubloov1.InspectFolderResponse{
				Path: repo.Dir, Exists: true, IsRepo: true, Remote: "github.com/hubloo/api", Branch: "main",
			},
		},
		"a subfolder, by its place in the tree": {
			folder: filepath.Join(repo.Dir, "apps", "mac"),
			want: &hubloov1.InspectFolderResponse{
				Path: filepath.Join(repo.Dir, "apps", "mac"), Exists: true, IsRepo: true, Remote: "github.com/hubloo/api",
				Branch: "main", Place: "apps/mac",
			},
		},
		"a linked worktree": {
			folder: worktree,
			want: &hubloov1.InspectFolderResponse{
				Path: worktree, Exists: true, IsRepo: true, Remote: "github.com/hubloo/api", Branch: "feat", Worktree: true,
			},
		},
		"a folder outside any repository": {
			folder: plain,
			want:   &hubloov1.InspectFolderResponse{Path: plain, Exists: true},
		},
		"a folder gone": {
			folder: filepath.Join(plain, "gone"),
			want:   &hubloov1.InspectFolderResponse{Path: filepath.Join(plain, "gone")},
		},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			got, err := inspector.Inspect(t.Context(), tc.folder, false)

			require.NoError(t, err)
			assert.True(t, proto.Equal(tc.want, got), "got %v", got)
		})
	}
}

func TestInspectAnswersTheFolderThroughItsLinks(t *testing.T) {
	t.Parallel()
	repo := workspacetest.NewRepo(t)
	repo.Commit("README.md", "hello\n", "start")
	link := filepath.Join(workspacetest.Dir(t), "link")
	require.NoError(t, os.Symlink(repo.Dir, link))

	got, err := project.NewFolderInspector(gitcli.New(zerolog.Nop()), worksitemocks.NewSites(t)).
		Inspect(t.Context(), link, false)

	require.NoError(t, err)
	resolved, err := filepath.EvalSymlinks(repo.Dir)
	require.NoError(t, err)
	assert.Equal(t, resolved, got.GetPath())
	assert.True(t, got.GetIsRepo())
	assert.Empty(t, got.GetRemote(), "a repository without a remote")
}

func TestInspectRefusesARelativePath(t *testing.T) {
	t.Parallel()
	_, err := project.NewFolderInspector(workspacemocks.NewGitRepository(t), worksitemocks.NewSites(t)).
		Inspect(t.Context(), "work/api", true)

	require.ErrorIs(t, err, project.ErrRelativeFolder)
}

func TestInspectFailsWhenGitCannotBeRead(t *testing.T) {
	t.Parallel()
	repo := workspacemocks.NewGitRepository(t)
	repo.EXPECT().Locate(mock.Anything, mock.Anything).Return(workspace.State{}, workspace.ErrGitTimeout)

	_, err := project.NewFolderInspector(repo, worksitemocks.NewSites(t)).Inspect(t.Context(), "/work/api", true)

	assert.ErrorIs(t, err, workspace.ErrGitTimeout)
}

func TestInspectTellsTheWorksitesWhenAsked(t *testing.T) {
	t.Parallel()
	repo := workspacetest.NewRepo(t)
	repo.Commit("README.md", "hello\n", "start")
	repo.Git("checkout", "--quiet", "-b", "feat/login")
	sites := worksitemocks.NewSites(t)
	sites.EXPECT().Offers(mock.Anything, repo.Dir).
		Return([]worksite.Offer{{Provider: "colony", Title: "Colony", Base: "main"}})

	got, err := project.NewFolderInspector(gitcli.New(zerolog.Nop()), sites).Inspect(t.Context(), repo.Dir, true)

	require.NoError(t, err)
	assert.Equal(t, "feat/login", got.GetBranch())
	assert.True(t, proto.Equal(&hubloov1.WorksiteOffer{Provider: "colony", Title: "Colony", Base: "main"},
		got.GetWorksites()[0]), "got %v", got.GetWorksites())
	assert.Len(t, got.GetWorksites(), 1)
}

func TestInspectAsksNoWorksiteForAFolderGone(t *testing.T) {
	t.Parallel()
	gone := filepath.Join(workspacetest.Dir(t), "gone")

	got, err := project.NewFolderInspector(gitcli.New(zerolog.Nop()), worksitemocks.NewSites(t)).Inspect(t.Context(), gone, true)

	require.NoError(t, err)
	assert.False(t, got.GetExists())
	assert.Empty(t, got.GetWorksites(), "the providers are not asked")
}

func TestInspectNamesNoBranchOnADetachedHead(t *testing.T) {
	t.Parallel()
	repo := workspacetest.NewRepo(t)
	repo.Commit("README.md", "hello\n", "start")
	repo.Git("checkout", "--quiet", "--detach")

	got, err := project.NewFolderInspector(gitcli.New(zerolog.Nop()), worksitemocks.NewSites(t)).Inspect(t.Context(), repo.Dir, false)

	require.NoError(t, err)
	assert.True(t, got.GetIsRepo())
	assert.Empty(t, got.GetBranch())
}
