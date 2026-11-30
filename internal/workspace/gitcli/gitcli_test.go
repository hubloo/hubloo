package gitcli_test

import (
	"bytes"
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/workspace"
	"github.com/hubloo/hubloo/internal/workspace/gitcli"
	"github.com/hubloo/hubloo/internal/workspace/workspacetest"
)

func TestGitCLIPassesTheContract(t *testing.T) {
	t.Parallel()
	workspacetest.Run(t, func(*testing.T) workspace.GitRepository { return gitcli.New(zerolog.Nop()) })
}

// fakeBinary stands for git: it runs the fake.sh of the folder it runs in. One executable serves
// every test, since macOS inspects each new executable on its first run.
var fakeBinary string

func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "fakegit")
	if err != nil {
		panic(err)
	}
	fakeBinary = filepath.Join(dir, "git")
	if err := os.WriteFile(fakeBinary, []byte("#!/bin/sh\n. \"$PWD/fake.sh\"\n"), 0o700); err != nil { //nolint:gosec // an executable on purpose
		panic(err)
	}
	// macOS inspects new executables one at a time, the test binaries of the other packages
	// included, so the first run can wait for seconds: it happens here, before any command runs
	// against a timeout.
	if err := os.WriteFile(filepath.Join(dir, "fake.sh"), nil, 0o600); err != nil {
		panic(err)
	}
	warm := exec.CommandContext(context.Background(), fakeBinary)
	warm.Dir = dir
	if err := warm.Run(); err != nil {
		panic(err)
	}
	code := m.Run()
	_ = os.RemoveAll(dir)
	os.Exit(code)
}

// repoDir returns a folder holding a .git, for git to be asked about it.
func repoDir(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	require.NoError(t, os.Mkdir(filepath.Join(dir, ".git"), 0o700))
	return dir
}

// fakeGit returns the options running a git that behaves as script, and the folder to run it in.
func fakeGit(t *testing.T, script string) (gitcli.Options, string) {
	t.Helper()
	dir := repoDir(t)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "fake.sh"), []byte(script+"\n"), 0o600))
	return gitcli.Options{Binary: fakeBinary}, dir
}

func TestStateFailsWithoutGit(t *testing.T) {
	t.Parallel()
	repo := gitcli.NewWithOptions(zerolog.Nop(), gitcli.Options{Binary: filepath.Join(t.TempDir(), "no-git")})

	_, err := repo.State(t.Context(), repoDir(t))

	require.ErrorIs(t, err, workspace.ErrGitNotFound)
}

func TestStateReportsABrokenRepository(t *testing.T) {
	t.Parallel()
	// A .git git cannot read: an error, not a folder outside any repository.
	_, err := gitcli.New(zerolog.Nop()).State(t.Context(), repoDir(t))

	require.Error(t, err)
}

func TestStateGivesUpOnAStuckGit(t *testing.T) {
	t.Parallel()
	opts, dir := fakeGit(t, "exec sleep 5")
	opts.Timeout = 50 * time.Millisecond
	repo := gitcli.NewWithOptions(zerolog.Nop(), opts)

	start := time.Now()
	_, err := repo.State(t.Context(), dir)

	require.ErrorIs(t, err, workspace.ErrGitTimeout)
	assert.Less(t, time.Since(start), 3*time.Second)
}

func TestStateStopsWhenCancelled(t *testing.T) {
	t.Parallel()
	opts, dir := fakeGit(t, "exec sleep 5")
	repo := gitcli.NewWithOptions(zerolog.Nop(), opts)
	ctx, cancel := context.WithTimeout(t.Context(), 50*time.Millisecond)
	defer cancel()

	_, err := repo.State(ctx, dir)

	require.ErrorIs(t, err, context.DeadlineExceeded)
	require.NotErrorIs(t, err, workspace.ErrGitTimeout)
}

func TestStateReportsAFailingGit(t *testing.T) {
	t.Parallel()
	opts, dir := fakeGit(t, "echo broken >&2; exit 3")
	repo := gitcli.NewWithOptions(zerolog.Nop(), opts)

	_, err := repo.State(t.Context(), dir)

	require.ErrorContains(t, err, "exit 3: broken")
}

// scripted answers the command whose subcommand is the first argument after the options.
func scripted(t *testing.T, answers string) (gitcli.Options, string) {
	t.Helper()
	return fakeGit(t, `shift
case "$1" in
`+answers+`
esac`)
}

// located answers the questions of rev-parse about the repository of the folder.
const located = `rev-parse) case "$2" in
  --path-format=absolute) printf 'true\n%s/.git\n%s/.git\n' "$PWD" "$PWD" ;;
  --show-toplevel) echo "$PWD" ;;
esac ;;`

func TestStateRefusesWhatGitCannotSay(t *testing.T) {
	t.Parallel()
	cases := map[string]string{
		"a strange location":   `rev-parse) echo one ;;`,
		"a refused repository": `rev-parse) echo 'fatal: detected dubious ownership' >&2; exit 128 ;;`,
		"a failing top level": `rev-parse) case "$2" in
  --path-format=absolute) printf 'true\n%s/.git\n%s/.git\n' "$PWD" "$PWD" ;;
  *) exit 128 ;;
esac ;;`,
		"a failing status":      located + ` status) exit 2 ;;`,
		"a strange status":      located + ` status) printf '# branch.ab nope\0' ;;`,
		"a failing diff":        located + ` status) printf '# branch.oid 0123456789\0' ;; diff) exit 2 ;;`,
		"a strange diff":        located + ` status) printf '# branch.oid 0123456789\0' ;; diff) echo nope ;;`,
		"a strange unborn diff": located + ` status) printf '# branch.oid (initial)\0' ;; diff) echo nope ;;`,
		"a failing unborn diff": located + ` status) printf '# branch.oid (initial)\0' ;; diff) exit 2 ;;`,
		"failing refs":          located + ` status) printf '# branch.oid 0123456789\0' ;; diff) ;; remote) exit 2 ;; for-each-ref) exit 2 ;;`,
		"a failing count": located + ` status) printf '# branch.oid 0123456789\0' ;; diff) ;; remote) ;;` +
			` for-each-ref) printf 'refs/remotes/origin/main\0\n' ;; rev-list) exit 2 ;;`,
		"a strange count": located + ` status) printf '# branch.oid 0123456789\0' ;; diff) ;; remote) ;;` +
			` for-each-ref) printf 'refs/remotes/origin/main\0\n' ;; rev-list) echo many ;;`,
	}
	for name, answers := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			opts, dir := scripted(t, answers)
			repo := gitcli.NewWithOptions(zerolog.Nop(), opts)

			_, err := repo.State(t.Context(), dir)

			require.Error(t, err)
		})
	}
}

func TestStateReadsAMasterDefaultBranchAndNoRemote(t *testing.T) {
	t.Parallel()
	opts, dir := scripted(t, located+`
status) printf '# branch.oid 0123456789\0# branch.head main\0' ;;
remote) exit 2 ;;
for-each-ref) printf 'refs/remotes/origin/master\0\n' ;;
rev-list) echo 4 ;;`)
	repo := gitcli.NewWithOptions(zerolog.Nop(), opts)

	st, err := repo.State(t.Context(), dir)

	require.NoError(t, err)
	assert.Equal(t, "master", st.DefaultBranch)
	assert.Empty(t, st.Remote)
	assert.Equal(t, 4, st.Ahead)
}

func TestARepositoryWithoutOriginIsNotAFailure(t *testing.T) {
	t.Parallel()
	opts, dir := scripted(t, located+`
status) printf '# branch.oid 0123456789\0# branch.head main\0' ;;
remote) echo "error: No such remote 'origin'" >&2; exit 2 ;;
for-each-ref) ;;`)
	var logs bytes.Buffer
	repo := gitcli.NewWithOptions(zerolog.New(&logs), opts)

	st, err := repo.State(t.Context(), dir)

	require.NoError(t, err)
	assert.Empty(t, st.Remote)
	assert.Empty(t, logs.String())
}

func TestAFailingGitIsLogged(t *testing.T) {
	t.Parallel()
	opts, dir := fakeGit(t, "echo broken >&2; exit 3")
	var logs bytes.Buffer
	repo := gitcli.NewWithOptions(zerolog.New(&logs), opts)

	_, err := repo.State(t.Context(), dir)

	require.Error(t, err)
	assert.Contains(t, logs.String(), "git failed")
}

func TestCommitsRefusesWhatGitCannotSay(t *testing.T) {
	t.Parallel()
	verifying := func(head, base string) string {
		return `rev-parse) case "$2" in
  --path-format=absolute) printf 'true\n%s/.git\n%s/.git\n' "$PWD" "$PWD" ;;
  --show-toplevel) echo "$PWD" ;;
  --verify) case "$4" in HEAD) ` + head + ` ;; *) ` + base + ` ;; esac ;;
esac ;;`
	}
	located := verifying("", "")
	cases := map[string]string{
		"a failing head":   verifying("exit 128", ""),
		"a failing verify": verifying("", "exit 128"),
		"a corrupt log":    located + ` log) echo 'fatal: bad object' >&2; exit 128 ;;`,
		"a failing log":    located + ` log) exit 2 ;;`,
		"a strange log":    located + ` log) printf 'abc\036' ;;`,
		"a strange time":   located + ` log) printf 'abc\037ab\037soon\037subject\036' ;;`,
	}
	for name, answers := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			opts, dir := scripted(t, answers)
			repo := gitcli.NewWithOptions(zerolog.Nop(), opts)

			_, err := repo.Commits(t.Context(), dir, "main", 1)

			require.Error(t, err)
		})
	}
}

func TestModuleProvidesTheGitRepository(t *testing.T) {
	t.Parallel()
	var repo workspace.GitRepository

	app := fxtest.New(t, fx.Supply(zerolog.Nop()), gitcli.Module, fx.Populate(&repo))
	app.RequireStart().RequireStop()

	assert.NotNil(t, repo)
}
