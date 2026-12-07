package workspacetest

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/workspace"
)

// Run checks that the GitRepository open returns reads the git state of real repositories the
// way every GitRepository must.
func Run(t *testing.T, open func(t *testing.T) workspace.GitRepository) {
	t.Helper()
	tests := map[string]func(contract, *testing.T){
		"a folder outside any repository":                         contract.notARepository,
		"a folder that does not exist":                            contract.missingFolder,
		"the git directory of a repository":                       contract.insideGitDir,
		"a repository before its first commit":                    contract.unborn,
		"a clean repository without remote":                       contract.clean,
		"a subfolder of a repository":                             contract.subfolder,
		"a link to a subfolder of a repository":                   contract.linkToSubfolder,
		"uncommitted lines, untracked included":                   contract.uncommitted,
		"a detached head":                                         contract.detached,
		"a branch ahead and behind its upstream":                  contract.upstream,
		"a branch without upstream":                               contract.noUpstream,
		"a linked worktree":                                       contract.worktree,
		"a remote added by hand":                                  contract.remoteAddedByHand,
		"a remote that is no hosting server":                      contract.localRemote,
		"the commits of a branch":                                 contract.commits,
		"the commits of a branch, limited":                        contract.commitsLimited,
		"the whole history without base":                          contract.commitsWithoutBase,
		"no commits before the first commit":                      contract.commitsUnborn,
		"commits against an unknown base":                         contract.commitsUnknownBase,
		"commits of a folder outside a repository":                contract.commitsNotARepository,
		"the changes of a branch, a worktree and untracked files": contract.changesListsCommittedUncommittedAndUntracked,
		"the changes without origin compare with head":            contract.changesWithoutOriginComparesWithHead,
		"the changes filtered by path":                            contract.changesFiltersByPath,
		"the changes past the most files":                         contract.changesTruncated,
		"where a folder lies in git":                              contract.locate,
		"the branch of a folder where it lies":                    contract.locateBranch,
		"the URL of origin":                                       contract.origin,
		"no origin":                                               contract.noOrigin,
		"no origin outside a repository":                          contract.originNotARepository,
	}
	for name, test := range tests {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			test(contract{repo: open(t)}, t)
		})
	}
}

type contract struct {
	repo workspace.GitRepository
}

func (c contract) state(t *testing.T, dir string) workspace.State {
	t.Helper()
	st, err := c.repo.State(t.Context(), dir)
	require.NoError(t, err)
	return st
}

func (c contract) notARepository(t *testing.T) {
	assert.Equal(t, workspace.State{}, c.state(t, Dir(t)))
}

func (c contract) linkToSubfolder(t *testing.T) {
	r := NewRepo(t)
	r.Commit("src/app/main.go", "package main\n", "start")
	link := filepath.Join(Dir(t), "link")
	require.NoError(t, os.Symlink(filepath.Join(r.Dir, "src", "app"), link))

	st := c.state(t, link)

	assert.True(t, st.IsRepo)
	assert.Equal(t, r.Dir, st.Root)
}

func (c contract) insideGitDir(t *testing.T) {
	r := NewRepo(t)
	r.Commit("a.txt", "1\n", "start")

	assert.Equal(t, workspace.State{}, c.state(t, filepath.Join(r.Dir, ".git", "refs")))
}

func (c contract) missingFolder(t *testing.T) {
	_, err := c.repo.State(t.Context(), filepath.Join(Dir(t), "missing"))

	require.ErrorIs(t, err, workspace.ErrDirectoryNotFound)
}

func (c contract) unborn(t *testing.T) {
	r := NewRepo(t)
	r.Write("staged.txt", "a\nb\n")
	r.Git("add", "staged.txt")
	r.Write("staged.txt", "a\nb\nc\n")
	r.Write("new.txt", "x")

	st := c.state(t, r.Dir)

	assert.Equal(t, workspace.State{
		IsRepo:    true,
		Root:      r.Dir,
		GitDir:    filepath.Join(r.Dir, ".git"),
		CommonDir: filepath.Join(r.Dir, ".git"),
		Branch:    "main",
		Added:     4,
	}, st)
}

func (c contract) clean(t *testing.T) {
	r := NewRepo(t)
	sha, _ := r.Commit("README.md", "hello\n", "start")

	st := c.state(t, r.Dir)

	assert.Equal(t, workspace.State{
		IsRepo:    true,
		Root:      r.Dir,
		GitDir:    filepath.Join(r.Dir, ".git"),
		CommonDir: filepath.Join(r.Dir, ".git"),
		Branch:    "main",
		Head:      sha[:7],
	}, st)
}

func (c contract) subfolder(t *testing.T) {
	r := NewRepo(t)
	r.Commit("src/app/main.go", "package main\n", "start")

	st := c.state(t, filepath.Join(r.Dir, "src", "app"))

	assert.Equal(t, r.Dir, st.Root)
	assert.Equal(t, "main", st.Branch)
}

func (c contract) uncommitted(t *testing.T) {
	r := NewRepo(t)
	r.Commit("a.txt", "1\n2\n3\n", "start")
	r.Commit(".gitignore", "*.log\n", "ignore the logs")
	r.Write("a.txt", "1\nTWO\n3\n4\n")
	r.Write("staged.txt", "s\n")
	r.Git("add", "staged.txt")
	r.Write("untracked.txt", "u1\nu2\nu3")
	r.Write("deep/er/untracked.txt", "d\n")
	r.Write("empty.txt", "")
	r.Write("binary.bin", "\x00\x01\x02\n\n")
	r.Write("ignored.log", "nope\nnope\n")
	r.Git("add", "--intent-to-add", "--", "binary.bin")

	st := c.state(t, r.Dir)

	// a.txt: +2 -1; staged.txt: +1; untracked.txt: +3; deep: +1; empty and binary: 0.
	assert.Equal(t, 7, st.Added)
	assert.Equal(t, 1, st.Removed)
}

func (c contract) detached(t *testing.T) {
	r := NewRepo(t)
	first, _ := r.Commit("a.txt", "1\n", "first")
	r.Commit("a.txt", "2\n", "second")
	r.Git("checkout", "--quiet", "--detach", first)

	st := c.state(t, r.Dir)

	assert.True(t, st.Detached)
	assert.Empty(t, st.Branch)
	assert.Equal(t, first[:7], st.Head)
}

func (c contract) upstream(t *testing.T) {
	remote := NewBare(t)
	seed := Clone(t, remote)
	seed.Commit("a.txt", "1\n", "start")
	seed.Git("push", "--quiet", "origin", "main")
	local := Clone(t, remote)
	other := Clone(t, remote)
	other.Commit("b.txt", "b\n", "theirs")
	other.Git("push", "--quiet", "origin", "main")
	local.Commit("c.txt", "c\n", "mine one")
	local.Commit("c.txt", "c\nc\n", "mine two")
	local.Git("fetch", "--quiet", "origin")

	st := c.state(t, local.Dir)

	assert.Equal(t, "origin/main", st.Upstream)
	assert.Equal(t, 2, st.Ahead)
	assert.Equal(t, 1, st.Behind)
	assert.Equal(t, "main", st.DefaultBranch)
	assert.Empty(t, st.Remote, "a remote on this machine is no hosting server")
}

func (c contract) noUpstream(t *testing.T) {
	remote := NewBare(t)
	seed := Clone(t, remote)
	seed.Commit("a.txt", "1\n", "start")
	seed.Git("push", "--quiet", "origin", "main")
	local := Clone(t, remote)
	local.Git("switch", "--quiet", "--create", "feat/thing")
	local.Commit("b.txt", "1\n", "one")
	local.Commit("b.txt", "2\n", "two")
	local.Commit("b.txt", "3\n", "three")

	st := c.state(t, local.Dir)

	assert.Equal(t, "feat/thing", st.Branch)
	assert.Empty(t, st.Upstream)
	assert.Equal(t, 3, st.Ahead)
	assert.Zero(t, st.Behind)
	assert.Equal(t, "main", st.DefaultBranch)
}

func (c contract) worktree(t *testing.T) {
	r := NewRepo(t)
	r.Commit("a.txt", "1\n", "start")
	path := filepath.Join(Dir(t), "wt-thing")
	r.Git("worktree", "add", "--quiet", "-b", "thing", path)
	require.NoError(t, os.WriteFile(filepath.Join(path, "a.txt"), []byte("1\n2\n"), 0o600))

	linked := c.state(t, path)
	main := c.state(t, r.Dir)

	assert.Equal(t, path, linked.Root)
	assert.Equal(t, "thing", linked.Branch)
	assert.Equal(t, "wt-thing", linked.Worktree)
	assert.Equal(t, filepath.Join(r.Dir, ".git"), linked.CommonDir)
	assert.Equal(t, filepath.Join(r.Dir, ".git", "worktrees", "wt-thing"), linked.GitDir)
	assert.Equal(t, 1, linked.Added)
	assert.Empty(t, main.Worktree)
	assert.Zero(t, main.Added)
}

func (c contract) localRemote(t *testing.T) {
	r := NewRepo(t)
	r.Commit("a/b.txt", "1\n", "start")
	r.Git("remote", "add", "origin", "ext::sh -c evil% github.com/owner/repo")

	st := c.state(t, filepath.Join(r.Dir, "a"))

	assert.Empty(t, st.Remote)
}

func (c contract) remoteAddedByHand(t *testing.T) {
	r := NewRepo(t)
	r.Commit("a.txt", "1\n", "start")
	r.Git("remote", "add", "origin", "git@GitHub.com:Owner/Repo.git")
	r.Git("update-ref", "refs/remotes/origin/main", "HEAD")
	r.Commit("a.txt", "2\n", "next")

	st := c.state(t, r.Dir)

	assert.Equal(t, "github.com/owner/repo", st.Remote)
	assert.Equal(t, "Repo", st.RemoteName, "the name keeps the case of the URL")
	assert.Equal(t, "main", st.DefaultBranch)
	assert.Equal(t, 1, st.Ahead)
}

// branched returns a repository whose branch feat holds three commits on top of main.
func branched(t *testing.T) (*Repo, []workspace.Commit) {
	t.Helper()
	r := NewRepo(t)
	r.Commit("a.txt", "1\n", "start")
	r.Git("switch", "--quiet", "--create", "feat")
	var commits []workspace.Commit
	for _, subject := range []string{"one", "two: with | odd chars", "three"} {
		sha, at := r.Commit("b.txt", subject+"\n", subject)
		commits = append([]workspace.Commit{{SHA: sha, ShortSHA: r.Git("rev-parse", "--short", sha), Subject: subject, Time: at}}, commits...)
	}
	return r, commits
}

func (c contract) commits(t *testing.T) {
	r, want := branched(t)

	got, err := c.repo.Commits(t.Context(), r.Dir, "main", 0)

	require.NoError(t, err)
	assert.Equal(t, want, got)
}

func (c contract) commitsLimited(t *testing.T) {
	r, want := branched(t)

	got, err := c.repo.Commits(t.Context(), r.Dir, "main", 2)

	require.NoError(t, err)
	assert.Equal(t, want[:2], got)
}

func (c contract) commitsWithoutBase(t *testing.T) {
	r, _ := branched(t)

	got, err := c.repo.Commits(t.Context(), r.Dir, "", 0)

	require.NoError(t, err)
	require.Len(t, got, 4)
	assert.Equal(t, "start", got[3].Subject)
}

func (c contract) commitsUnborn(t *testing.T) {
	got, err := c.repo.Commits(t.Context(), NewRepo(t).Dir, "", 0)

	require.NoError(t, err)
	assert.Empty(t, got)
}

func (c contract) commitsUnknownBase(t *testing.T) {
	r, _ := branched(t)

	for _, base := range []string{"nope", "--all"} {
		_, err := c.repo.Commits(t.Context(), r.Dir, base, 0)

		require.ErrorIs(t, err, workspace.ErrUnknownRevision, base)
	}
}

func (c contract) commitsNotARepository(t *testing.T) {
	_, err := c.repo.Commits(t.Context(), Dir(t), "main", 0)

	require.ErrorIs(t, err, workspace.ErrNotARepository)
}

func (c contract) locate(t *testing.T) {
	r := NewRepo(t)
	r.Commit("apps/mac/a.txt", "1\n", "start")
	r.Git("remote", "add", "origin", "https://github.com/Hubloo/Api.git")
	r.Write("apps/mac/new.txt", "untracked\n")
	linked := filepath.Join(Dir(t), "wt-thing")
	r.Git("worktree", "add", "--quiet", "-b", "thing", linked)

	top, err := c.repo.Locate(t.Context(), r.Dir)
	require.NoError(t, err)
	assert.Equal(t, workspace.State{
		IsRepo: true, Root: r.Dir, GitDir: filepath.Join(r.Dir, ".git"), CommonDir: filepath.Join(r.Dir, ".git"),
		Branch: "main", Remote: "github.com/hubloo/api", RemoteName: "Api",
	}, top, "only where it lies and its branch, never its changes")
	sub, err := c.repo.Locate(t.Context(), filepath.Join(r.Dir, "apps", "mac"))
	require.NoError(t, err)
	assert.Equal(t, r.Dir, sub.Root)
	wt, err := c.repo.Locate(t.Context(), linked)
	require.NoError(t, err)
	assert.Equal(t, "wt-thing", wt.Worktree)
	assert.Equal(t, "github.com/hubloo/api", wt.Remote)
	outside, err := c.repo.Locate(t.Context(), Dir(t))
	require.NoError(t, err)
	assert.Equal(t, workspace.State{}, outside)
	_, err = c.repo.Locate(t.Context(), filepath.Join(Dir(t), "gone"))
	require.ErrorIs(t, err, workspace.ErrDirectoryNotFound)
}

func (c contract) locateBranch(t *testing.T) {
	remote := NewBare(t)
	seed := Clone(t, remote)
	seed.Commit("a.txt", "1\n", "start")
	seed.Git("push", "--quiet", "origin", "main")
	local := Clone(t, remote)
	local.Git("switch", "--quiet", "--create", "feat/login")

	onBranch, err := c.repo.Locate(t.Context(), local.Dir)
	require.NoError(t, err)
	local.Git("checkout", "--quiet", "--detach")
	detached, err := c.repo.Locate(t.Context(), local.Dir)
	require.NoError(t, err)
	unborn, err := c.repo.Locate(t.Context(), NewRepo(t).Dir)
	require.NoError(t, err)

	assert.Equal(t, "feat/login", onBranch.Branch)
	assert.False(t, onBranch.Detached)
	assert.Equal(t, "main", onBranch.DefaultBranch, "the default branch of origin")
	assert.Empty(t, detached.Branch)
	assert.True(t, detached.Detached)
	assert.Equal(t, "main", unborn.Branch, "the branch before its first commit")
	assert.Empty(t, unborn.DefaultBranch, "no origin")
}

func (c contract) origin(t *testing.T) {
	r := NewRepo(t)
	r.Commit("apps/a.txt", "1\n", "start")
	r.Git("remote", "add", "origin", "git@GitHub.com:Owner/Repo.git")

	url, err := c.repo.Origin(t.Context(), filepath.Join(r.Dir, "apps"))

	require.NoError(t, err)
	assert.Equal(t, "git@GitHub.com:Owner/Repo.git", url, "as the configuration writes it")
}

func (c contract) noOrigin(t *testing.T) {
	r := NewRepo(t)
	r.Commit("a.txt", "1\n", "start")

	url, err := c.repo.Origin(t.Context(), r.Dir)

	require.NoError(t, err)
	assert.Empty(t, url)
}

func (c contract) originNotARepository(t *testing.T) {
	_, err := c.repo.Origin(t.Context(), Dir(t))

	assert.ErrorIs(t, err, workspace.ErrNotARepository)
}

// withOrigin returns a clone of a bare remote whose main holds a.txt and b.txt.
func withOrigin(t *testing.T) *Repo {
	t.Helper()
	remote := NewBare(t)
	seed := Clone(t, remote)
	seed.Commit("a.txt", "1\n2\n", "start")
	seed.Commit("b.txt", "1\n", "second")
	seed.Git("push", "--quiet", "origin", "main")
	return Clone(t, remote)
}

func (c contract) changesListsCommittedUncommittedAndUntracked(t *testing.T) {
	r := withOrigin(t)
	r.Git("switch", "--quiet", "--create", "feat")
	r.Commit("c.txt", "1\n2\n3\n", "add c")
	r.Write("a.txt", "1\nchanged\n3\n")
	r.Write("new.txt", "x\ny\n")

	got, err := c.repo.Changes(t.Context(), r.Dir)

	require.NoError(t, err)
	assert.False(t, got.Truncated)
	require.Len(t, got.Files, 3)
	byPath := map[string]workspace.FileChange{}
	for _, change := range got.Files {
		byPath[change.Path] = change
	}
	assert.Equal(t, "added", byPath["c.txt"].Status)
	assert.Equal(t, 3, byPath["c.txt"].Added)
	assert.Equal(t, 0, byPath["c.txt"].Removed)
	assert.Contains(t, byPath["c.txt"].Diff, "+3")
	assert.Equal(t, "modified", byPath["a.txt"].Status)
	assert.Equal(t, 2, byPath["a.txt"].Added)
	assert.Equal(t, 1, byPath["a.txt"].Removed)
	assert.Contains(t, byPath["a.txt"].Diff, "-2")
	assert.Contains(t, byPath["a.txt"].Diff, "+changed")
	assert.Equal(t, "untracked", byPath["new.txt"].Status)
	assert.Equal(t, 2, byPath["new.txt"].Added)
	assert.Contains(t, byPath["new.txt"].Diff, "+y")
	assert.Contains(t, byPath["new.txt"].Diff, "new file mode 100644\n--- /dev/null\n+++ b/new.txt\n@@ -0,0 +1,2 @@\n")
}

func (c contract) changesWithoutOriginComparesWithHead(t *testing.T) {
	r := NewRepo(t)
	r.Commit("a.txt", "1\n2\n", "start")
	r.Commit("gone.txt", "1\n", "second")
	r.Git("switch", "--quiet", "--create", "feat")
	r.Commit("c.txt", "1\n", "committed, not a change")
	r.Git("rm", "--quiet", "gone.txt")
	r.Git("mv", "a.txt", "moved.txt")

	got, err := c.repo.Changes(t.Context(), r.Dir)

	require.NoError(t, err)
	statuses := map[string]string{}
	for _, change := range got.Files {
		statuses[change.Path] = change.Status
	}
	assert.Equal(t, map[string]string{"gone.txt": "deleted", "moved.txt": "renamed"}, statuses)
}

func (c contract) changesFiltersByPath(t *testing.T) {
	r := NewRepo(t)
	r.Commit("a.txt", "1\n", "start")
	r.Commit("dir/b.txt", "1\n", "second")
	r.Write("a.txt", "2\n")
	r.Write("dir/b.txt", "2\n")
	r.Write("dir/new.txt", "n\n")
	r.Write("other.txt", "o\n")

	got, err := c.repo.Changes(t.Context(), r.Dir, "a.txt", "dir")

	require.NoError(t, err)
	var paths []string
	for _, change := range got.Files {
		paths = append(paths, change.Path)
	}
	assert.ElementsMatch(t, []string{"a.txt", "dir/b.txt", "dir/new.txt"}, paths)
}

func (c contract) changesTruncated(t *testing.T) {
	r := NewRepo(t)
	r.Commit("a.txt", "1\n", "start")
	r.Write("a.txt", "2\n")
	for i := range workspace.MaxChangedFiles - 1 {
		r.Write(fmt.Sprintf("new/%03d.txt", i), "n\n")
	}

	got, err := c.repo.Changes(t.Context(), r.Dir)

	require.NoError(t, err)
	assert.Len(t, got.Files, workspace.MaxChangedFiles)
	assert.False(t, got.Truncated, "as many files as the most is all of them")

	r.Write("new/last.txt", "n\n")
	got, err = c.repo.Changes(t.Context(), r.Dir)

	require.NoError(t, err)
	assert.Len(t, got.Files, workspace.MaxChangedFiles)
	assert.True(t, got.Truncated, "one more is left out, and said")
	assert.True(t, slices.ContainsFunc(got.Files, func(f workspace.FileChange) bool { return f.Path == "a.txt" }),
		"the files git tracks come first")
}
