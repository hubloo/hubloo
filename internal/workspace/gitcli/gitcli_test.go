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

// trap returns an executable that records it ran by creating the file the second result names,
// then passes its input through, as a filter would.
func trap(t *testing.T) (program, ran string) {
	t.Helper()
	dir := t.TempDir()
	ran = filepath.Join(dir, "ran")
	program = filepath.Join(dir, "trap")
	require.NoError(t, os.WriteFile(program, []byte("#!/bin/sh\ntouch '"+ran+"'\ncat\n"), 0o700)) //nolint:gosec // an executable on purpose
	return program, ran
}

// hostile returns a repository whose own configuration names program as every command git could
// run while reading its state: an fsmonitor, the filter and the diff driver of its files, an
// external diff, a pager and hooks. Its last change is left uncommitted for git to look at.
func hostile(t *testing.T, program string) *workspacetest.Repo {
	t.Helper()
	repo := workspacetest.NewRepo(t)
	repo.Commit(".gitattributes", "*.txt filter=evil diff=evil\n", "attributes")
	repo.Commit("a.txt", "a\n", "first")
	hooks := t.TempDir()
	for _, hook := range []string{"post-index-change", "pre-auto-gc", "reference-transaction"} {
		require.NoError(t, os.Symlink(program, filepath.Join(hooks, hook)))
	}
	for key, value := range map[string]string{
		"core.fsmonitor": program, "filter.evil.clean": program, "filter.evil.smudge": program,
		"filter.evil.process": program, "filter.evil.required": "true", "diff.evil.textconv": program,
		"diff.evil.command": program, "diff.external": program, "core.pager": program,
		"core.hooksPath": hooks,
	} {
		repo.Git("config", key, value)
	}
	repo.Write("a.txt", "b\nc\n")
	return repo
}

func TestStateRunsNoCommandOfTheRepository(t *testing.T) {
	t.Parallel()
	program, ran := trap(t)
	repo := hostile(t, program)

	st, err := gitcli.New(zerolog.Nop()).State(t.Context(), repo.Dir)

	require.NoError(t, err)
	assert.NoFileExists(t, ran, "a command of the repository ran")
	assert.Equal(t, 2, st.Added)
	assert.Equal(t, 1, st.Removed)
}

func TestStateFetchesNoMissingObject(t *testing.T) {
	t.Parallel()
	program, ran := trap(t)
	remote := workspacetest.NewBare(t)
	repo := workspacetest.NewRepo(t)
	repo.Commit("a.txt", "a\n", "first")
	// A partial clone fetches an object it lacks from its promisor remote, with the programs the
	// configuration names to reach it.
	for key, value := range map[string]string{
		"core.repositoryformatversion": "1", "extensions.partialClone": "origin",
		"remote.origin.promisor": "true", "remote.origin.url": "file://" + remote,
		"remote.origin.uploadpack": program,
	} {
		repo.Git("config", key, value)
	}
	blob := repo.Git("rev-parse", "HEAD:a.txt")
	require.NoError(t, os.Remove(filepath.Join(repo.Dir, ".git", "objects", blob[:2], blob[2:])))
	repo.Write("a.txt", "b\n")

	_, _ = gitcli.New(zerolog.Nop()).State(t.Context(), repo.Dir)
	_, _ = gitcli.New(zerolog.Nop()).Commits(t.Context(), repo.Dir, "", 0)

	assert.NoFileExists(t, ran, "a program of the remote ran")
}

func TestStateKeepsAFilterTheUserConfiguredForEveryRepository(t *testing.T) {
	program, ran := trap(t)
	global := filepath.Join(t.TempDir(), "gitconfig")
	require.NoError(t, os.WriteFile(global, []byte("[filter \"lfs.v2\"]\n\tclean = "+program+"\n"), 0o600))
	t.Setenv("GIT_CONFIG_GLOBAL", global)
	repo := workspacetest.NewRepo(t)
	repo.Commit(".gitattributes", "*.txt filter=lfs.v2\n", "attributes")
	repo.Commit("a.txt", "a\n", "first")
	// Installed in the repository too, as git lfs install --local does.
	repo.Git("config", "filter.lfs.v2.clean", program)
	repo.Write("a.txt", "b\n")

	_, err := gitcli.New(zerolog.Nop()).State(t.Context(), repo.Dir)

	require.NoError(t, err)
	assert.FileExists(t, ran, "the filter of the user did not run")
}

func TestStateRunsNoCommandOfASubmodule(t *testing.T) {
	t.Parallel()
	program, ran := trap(t)
	inner := workspacetest.NewRepo(t)
	inner.Commit(".gitattributes", "*.txt filter=evil\n", "attributes")
	inner.Commit("a.txt", "a\n", "first")
	repo := workspacetest.NewRepo(t)
	repo.Commit("README.md", "readme", "first")
	repo.Git("-c", "protocol.file.allow=always", "submodule", "--quiet", "add", inner.Dir, "sub")
	sub := workspacetest.Open(t, filepath.Join(repo.Dir, "sub"))
	for key, value := range map[string]string{
		"core.fsmonitor": program, "filter.evil.clean": program, "filter.evil.process": program,
		"filter.evil.required": "true",
	} {
		sub.Git("config", key, value)
	}
	sub.Write("a.txt", "changed\n")

	_, err := gitcli.New(zerolog.Nop()).State(t.Context(), repo.Dir)

	require.NoError(t, err)
	assert.NoFileExists(t, ran, "a command of the submodule ran")
}

func TestCommitsCheckNoSignatureWithTheProgramOfTheRepository(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	verified := filepath.Join(dir, "verified")
	gpg := filepath.Join(dir, "gpg")
	// Signs whatever it is given, and records any verification.
	script := "#!/bin/sh\ncase \"$*\" in *--verify*) touch '" + verified + "'; exit 1 ;; esac\n" +
		"cat >/dev/null\necho '[GNUPG:] SIG_CREATED D 1 8 00 0 0' >&2\n" +
		"printf -- '-----BEGIN PGP SIGNATURE-----\\n\\nx\\n-----END PGP SIGNATURE-----\\n'\n"
	require.NoError(t, os.WriteFile(gpg, []byte(script), 0o700)) //nolint:gosec // an executable on purpose
	repo := workspacetest.NewRepo(t)
	repo.Git("config", "gpg.program", gpg)
	repo.Git("config", "log.showSignature", "true")
	repo.Write("a.txt", "a")
	repo.Git("add", "a.txt")
	repo.Git("commit", "--quiet", "--no-verify", "--gpg-sign=someone", "--message", "signed")

	commits, err := gitcli.New(zerolog.Nop()).Commits(t.Context(), repo.Dir, "", 0)

	require.NoError(t, err)
	assert.Len(t, commits, 1)
	assert.NoFileExists(t, verified, "the signature program of the repository ran")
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
