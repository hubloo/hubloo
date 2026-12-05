// Package gitcli reads the git state of folders by running the git binary of the machine.
package gitcli

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/workspace"
)

// Module provides the git binary of the machine as the GitRepository.
var Module = fx.Module("gitcli", fx.Provide(New))

// DefaultTimeout bounds each git command: none of them touches the network, so a longer one is
// stuck (a lock, a hung filesystem).
const DefaultTimeout = 10 * time.Second

// Options tune how git runs.
type Options struct {
	// Binary is the git executable; "git", found on the PATH, when empty.
	Binary string
	// Timeout bounds each command; DefaultTimeout when zero.
	Timeout time.Duration
}

type gitCLI struct {
	binary  string
	timeout time.Duration
	log     zerolog.Logger
	lines   *lineCounter
	gates   *gates
}

// New returns the GitRepository running the git found on the PATH.
func New(log zerolog.Logger) workspace.GitRepository {
	return NewWithOptions(log, Options{})
}

// NewWithOptions is New with the binary and the timeout of opts.
func NewWithOptions(log zerolog.Logger, opts Options) workspace.GitRepository {
	if opts.Binary == "" {
		opts.Binary = "git"
	}
	if opts.Timeout <= 0 {
		opts.Timeout = DefaultTimeout
	}
	return &gitCLI{binary: opts.Binary, timeout: opts.Timeout, log: log, lines: newLineCounter(), gates: newGates(opts.Timeout)}
}

// exitError is a git command that ran and failed.
type exitError struct {
	args   []string
	code   int
	stderr string
}

func (e *exitError) Error() string {
	return fmt.Sprintf("git %s: exit %d: %s", strings.Join(e.args, " "), e.code, e.stderr)
}

// exitCode returns the exit code of a git command that ran and failed, or -1.
func exitCode(err error) int {
	var exit *exitError
	if errors.As(err, &exit) {
		return exit.code
	}
	return -1
}

// run runs git in dir and returns its standard output; a failure is logged.
func (g *gitCLI) run(ctx context.Context, dir string, args ...string) (string, error) {
	return g.runExpecting(ctx, dir, -1, args...)
}

// runExpecting is run for a command whose exit with the code expected is an answer, not a
// failure: it returns that exitError as run does, without logging it.
func (g *gitCLI) runExpecting(ctx context.Context, dir string, expected int, args ...string) (string, error) {
	return g.runWith(ctx, dir, expected, nil, args...)
}

// runWith is runExpecting with settings over the neutral ones.
func (g *gitCLI) runWith(parent context.Context, dir string, expected int, settings []workspace.GitSetting, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(parent, g.timeout)
	defer cancel()
	// --no-optional-locks keeps git status from rewriting the index, which the Watcher would
	// see as a change and answer with another git status.
	full := append([]string{"--no-optional-locks"}, args...)
	cmd := exec.CommandContext(ctx, g.binary, full...) //nolint:gosec // git, given its arguments as separate words
	cmd.Dir = dir
	cmd.Env = workspace.GitEnvironment(cmd.Environ(), settings...)
	// git runs in a process group of its own, killed as a whole: a git stuck on a file takes
	// down the commands it started with it.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error {
		return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) //nolint:wrapcheck // read back by exec
	}
	// A killed git can leave a child holding its output open: stop waiting for it.
	cmd.WaitDelay = time.Second
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	start := time.Now()
	err := cmd.Run()
	if err == nil {
		return stdout.String(), nil
	}
	failure := g.failure(parent, ctx, dir, args, err, strings.TrimSpace(stderr.String()))
	if exitCode(failure) != expected {
		g.log.Debug().Err(err).Strs("args", args).Dur("took", time.Since(start)).Msg("git failed")
	}
	return "", failure
}

// failure is the error of a git command that failed with err, ctx bounding it within parent.
func (g *gitCLI) failure(parent, ctx context.Context, dir string, args []string, err error, stderr string) error {
	if parent.Err() != nil {
		return fmt.Errorf("git %s: %w", args[0], parent.Err())
	}
	if ctx.Err() != nil {
		return fmt.Errorf("git %s after %s: %w", args[0], g.timeout, workspace.ErrGitTimeout)
	}
	var exit *exec.ExitError
	if errors.As(err, &exit) {
		return &exitError{args: args, code: exit.ExitCode(), stderr: stderr}
	}
	// A folder deleted while the command starts fails the start as a missing binary would: macOS
	// reports the chdir of the child as a fork/exec of the binary. Looking at the folder tells
	// them apart.
	var path *fs.PathError
	gone := errors.As(err, &path) && path.Op == "chdir"
	if !gone {
		folder, lookErr := bounded(parent, g.timeout, "look at "+dir, func() bool { return isDir(dir) })
		if lookErr != nil {
			return lookErr
		}
		gone = !folder
	}
	if gone {
		return fmt.Errorf("%s: %w", dir, workspace.ErrDirectoryNotFound)
	}
	if errors.Is(err, exec.ErrNotFound) || errors.Is(err, fs.ErrNotExist) || errors.Is(err, fs.ErrPermission) {
		return fmt.Errorf("run %s: %w: %w", g.binary, workspace.ErrGitNotFound, err)
	}
	return fmt.Errorf("run git %s: %w", args[0], err)
}

// isDir tells whether dir is a folder.
func isDir(dir string) bool {
	info, err := os.Stat(dir)
	return err == nil && info.IsDir()
}

// place is where a folder lies: whether it is one, and whether it is under a .git.
type place struct {
	folder, underGit bool
}

// bounded runs call, which touches the files of what, within the timeout of a command and ctx: a
// hung file system holds a look at a file as it holds git. The call runs on in the background
// until it returns; the folder backs off meanwhile, as after a git that timed out.
func bounded[T any](ctx context.Context, timeout time.Duration, what string, call func() T) (T, error) {
	var zero T
	result := make(chan T, 1)
	go func() { result <- call() }()
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case v := <-result:
		return v, nil
	case <-timer.C:
		return zero, fmt.Errorf("%s after %s: %w", what, timeout, workspace.ErrGitTimeout)
	case <-ctx.Done():
		return zero, fmt.Errorf("%s: %w", what, ctx.Err())
	}
}

// where tells where dir lies, within the timeout of a command.
func (g *gitCLI) where(ctx context.Context, dir string) (place, error) {
	return bounded(ctx, g.timeout, "look at "+dir, func() place {
		p := place{folder: isDir(dir)}
		// git answers a folder outside any repository with the same failure as a repository
		// it refuses (dubious ownership, corruption), in words that depend on the language:
		// looking for .git as git does tells them apart, and leaves every failure of git an
		// error.
		p.underGit = p.folder && underGit(dir)
		return p
	})
}

// locate finds the repository of dir: its root and its git directories.
func (g *gitCLI) locate(ctx context.Context, dir string) (workspace.State, error) {
	p, err := g.where(ctx, dir)
	switch {
	case err != nil:
		return workspace.State{}, err
	case !p.folder:
		return workspace.State{}, fmt.Errorf("%s: %w", dir, workspace.ErrDirectoryNotFound)
	case !p.underGit:
		return workspace.State{}, workspace.ErrNotARepository
	}
	out, err := g.run(ctx, dir, "rev-parse", "--path-format=absolute", "--is-inside-work-tree", "--git-dir", "--git-common-dir")
	if err != nil {
		return workspace.State{}, err
	}
	lines := strings.Split(strings.TrimSpace(out), "\n")
	if len(lines) != 3 {
		return workspace.State{}, fmt.Errorf("read the repository of %s from %q", dir, out)
	}
	if lines[0] != "true" {
		// Inside a git directory or a bare repository: no working tree.
		return workspace.State{}, workspace.ErrNotARepository
	}
	root, err := g.run(ctx, dir, "rev-parse", "--show-toplevel")
	if err != nil {
		return workspace.State{}, err
	}
	st := workspace.State{
		IsRepo:    true,
		Root:      strings.TrimSpace(root),
		GitDir:    filepath.Clean(lines[1]),
		CommonDir: filepath.Clean(lines[2]),
	}
	if st.GitDir != st.CommonDir {
		st.Worktree = filepath.Base(st.GitDir)
	}
	return st, nil
}

// underGit tells whether dir or one of its parents holds a .git, a folder or the file of a linked
// worktree. Like git, it searches from the folder its links lead to, and does not look past the
// file system that folder lives on. A .git that is neither, a named pipe for one, holds no
// repository, and git would hang reading it.
func underGit(dir string) bool {
	dir, err := filepath.EvalSymlinks(dir)
	if err != nil {
		return false
	}
	if dir, err = filepath.Abs(dir); err != nil {
		return false
	}
	start, err := os.Stat(dir)
	if err != nil {
		return false
	}
	for {
		if info, err := os.Lstat(filepath.Join(dir, ".git")); err == nil {
			mode := info.Mode()
			return mode.IsDir() || mode.IsRegular() || mode&fs.ModeSymlink != 0
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return false
		}
		info, err := os.Stat(parent)
		if err != nil || !sameDevice(start, info) {
			return false
		}
		dir = parent
	}
}

// sameDevice tells whether two files live on the same file system.
func sameDevice(a, b os.FileInfo) bool {
	sa, okA := a.Sys().(*syscall.Stat_t)
	sb, okB := b.Sys().(*syscall.Stat_t)
	return okA && okB && sa.Dev == sb.Dev
}

func (g *gitCLI) State(ctx context.Context, dir string) (_ workspace.State, err error) {
	release, err := g.gates.enter(ctx, dir)
	if err != nil {
		return workspace.State{}, err
	}
	defer func() { release(err) }()
	return g.state(ctx, dir)
}

func (g *gitCLI) Locate(ctx context.Context, dir string) (workspace.State, error) {
	st, err := g.locate(ctx, dir)
	if errors.Is(err, workspace.ErrNotARepository) {
		return workspace.State{}, nil
	}
	if err != nil {
		return workspace.State{}, err
	}
	if err := g.head(ctx, &st); err != nil {
		return workspace.State{}, err
	}
	if err := g.origin(ctx, &st, nil); err != nil {
		return workspace.State{}, err
	}
	return st, nil
}

// notASymbolicRef is the exit code of git symbolic-ref --quiet for a HEAD that names no branch.
const notASymbolicRef = 1

// head reads the current branch from HEAD alone, or that HEAD is detached, without reading the
// changes: a branch before its first commit is named all the same.
func (g *gitCLI) head(ctx context.Context, st *workspace.State) error {
	out, err := g.runExpecting(ctx, st.Root, notASymbolicRef, "symbolic-ref", "--quiet", "--short", "HEAD")
	if exitCode(err) == notASymbolicRef {
		st.Detached = true
		return nil
	}
	if err != nil {
		return err
	}
	st.Branch = strings.TrimSpace(out)
	return nil
}

func (g *gitCLI) Origin(ctx context.Context, dir string) (string, error) {
	st, err := g.locate(ctx, dir)
	if err != nil {
		return "", err
	}
	url, err := g.runExpecting(ctx, st.Root, noSuchRemote, "remote", "get-url", "origin")
	if exitCode(err) == noSuchRemote {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(url), nil
}

func (g *gitCLI) state(ctx context.Context, dir string) (workspace.State, error) {
	st, err := g.locate(ctx, dir)
	if errors.Is(err, workspace.ErrNotARepository) {
		return workspace.State{}, nil
	}
	if err != nil {
		return workspace.State{}, err
	}
	filters, err := g.filtersOf(ctx, st.Root)
	if err != nil {
		return workspace.State{}, err
	}
	steps := []func(context.Context, *workspace.State, []workspace.GitSetting) error{g.status, g.diff, g.origin}
	for _, step := range steps {
		if err := step(ctx, &st, filters); err != nil {
			return workspace.State{}, err
		}
	}
	if st.Upstream == "" && st.DefaultBranch != "" && st.Head != "" {
		if st.Ahead, err = g.count(ctx, st.Root, "refs/remotes/origin/"+st.DefaultBranch+"..HEAD"); err != nil {
			return workspace.State{}, err
		}
	}
	return st, nil
}

// status reads the branch, HEAD, the upstream and the lines of the untracked files, with filters
// over the neutral settings. It leaves the working trees of the submodules alone: git would read
// each with its own configuration.
func (g *gitCLI) status(ctx context.Context, st *workspace.State, filters []workspace.GitSetting) error {
	out, err := g.runWith(ctx, st.Root, -1, filters,
		"status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all", "--ignore-submodules=dirty")
	if err != nil {
		return err
	}
	parsed, err := parseStatus(out)
	if err != nil {
		return err
	}
	if parsed.oid != unbornOID && len(parsed.oid) >= 7 {
		st.Head = parsed.oid[:7]
	}
	if parsed.branch == detachedHead {
		st.Detached = true
	} else {
		st.Branch = parsed.branch
	}
	st.Upstream, st.Ahead, st.Behind = parsed.upstream, parsed.ahead, parsed.behind
	ctx, cancel := context.WithTimeout(ctx, g.timeout)
	defer cancel()
	type count struct {
		added int
		err   error
	}
	// The count stops at its deadline between files; a read that hangs is left behind.
	counted, err := bounded(ctx, g.timeout, "count the untracked lines", func() count {
		added, err := g.lines.count(ctx, st.Root, parsed.untracked)
		return count{added, err}
	})
	if err == nil {
		err = counted.err
	}
	if err != nil {
		return err
	}
	added := counted.added
	st.Added += added
	return nil
}

// diff adds the lines changed in the tracked files, staged or not, with filters over the neutral
// settings, and none of the programs a repository may name to compare its files.
func (g *gitCLI) diff(ctx context.Context, st *workspace.State, filters []workspace.GitSetting) error {
	diff := func(args ...string) (string, error) {
		return g.runWith(ctx, st.Root, -1, filters,
			append([]string{"diff", "--numstat", "--no-ext-diff", "--no-textconv", "--ignore-submodules=dirty"}, args...)...)
	}
	var outs []string
	if st.Head != "" {
		out, err := diff("HEAD", "--")
		if err != nil {
			return err
		}
		outs = append(outs, out)
	} else {
		// Before the first commit there is no HEAD to compare with: the staged files compare
		// with nothing, then the working tree with the index.
		for _, args := range [][]string{{"--cached", "--"}, {"--"}} {
			out, err := diff(args...)
			if err != nil {
				return err
			}
			outs = append(outs, out)
		}
	}
	for _, out := range outs {
		added, removed, err := parseNumstat(out)
		if err != nil {
			return err
		}
		st.Added += added
		st.Removed += removed
	}
	return nil
}

// noSuchRemote is the exit code of git remote get-url for a remote the repository does not have.
const noSuchRemote = 2

// origin reads the URL and the default branch of origin; a repository without origin has neither.
func (g *gitCLI) origin(ctx context.Context, st *workspace.State, _ []workspace.GitSetting) error {
	if err := g.remote(ctx, st); err != nil {
		return err
	}
	// origin/HEAD names the default branch after a clone; a remote added by hand has none,
	// and then main or master stands for it.
	refs, err := g.run(ctx, st.Root, "for-each-ref", "--format=%(refname)%00%(symref)",
		"refs/remotes/origin/HEAD", "refs/remotes/origin/main", "refs/remotes/origin/master")
	if err != nil {
		return err
	}
	st.DefaultBranch = defaultBranch(refs)
	return nil
}

// remote reads the URL of origin; a repository without origin has none.
func (g *gitCLI) remote(ctx context.Context, st *workspace.State) error {
	url, err := g.runExpecting(ctx, st.Root, noSuchRemote, "remote", "get-url", "origin")
	switch {
	case err == nil:
		st.Remote, st.RemoteName = workspace.NormalizeRemoteURL(url), workspace.RemoteName(url)
	case exitCode(err) < 0:
		return err
	}
	return nil
}

func defaultBranch(refs string) string {
	const prefix = "refs/remotes/origin/"
	found := map[string]bool{}
	for line := range strings.Lines(refs) {
		name, symref, _ := strings.Cut(strings.TrimRight(line, "\n"), "\x00")
		if name == prefix+"HEAD" && strings.HasPrefix(symref, prefix) {
			return strings.TrimPrefix(symref, prefix)
		}
		found[strings.TrimPrefix(name, prefix)] = true
	}
	for _, name := range []string{"main", "master"} {
		if found[name] {
			return name
		}
	}
	return ""
}

func (g *gitCLI) count(ctx context.Context, dir, revs string) (int, error) {
	out, err := g.run(ctx, dir, "rev-list", "--count", revs, "--")
	if err != nil {
		return 0, err
	}
	n, err := strconv.Atoi(strings.TrimSpace(out))
	if err != nil {
		return 0, fmt.Errorf("read the count of %s from %q: %w", revs, out, err)
	}
	return n, nil
}

// fieldSep and recordSep split the fields and the commits of git log: bytes a subject never holds.
const (
	fieldSep  = "\x1f"
	recordSep = "\x1e"
)

func (g *gitCLI) Commits(ctx context.Context, dir, base string, limit int) (_ []workspace.Commit, err error) {
	release, err := g.gates.enter(ctx, dir)
	if err != nil {
		return nil, err
	}
	defer func() { release(err) }()
	return g.commits(ctx, dir, base, limit)
}

func (g *gitCLI) commits(ctx context.Context, dir, base string, limit int) ([]workspace.Commit, error) {
	st, err := g.locate(ctx, dir)
	if err != nil {
		return nil, err
	}
	args := []string{"log", "--format=%H" + fieldSep + "%h" + fieldSep + "%ct" + fieldSep + "%s" + recordSep}
	if limit > 0 {
		args = append(args, "--max-count="+strconv.Itoa(limit))
	}
	// Before the first commit HEAD names nothing: there is no commit to list.
	if _, err := g.run(ctx, st.Root, "rev-parse", "--verify", "--quiet", "HEAD"); exitCode(err) == 1 {
		return nil, nil
	} else if err != nil {
		return nil, err
	}
	revs := "HEAD"
	if base != "" {
		if err := g.verify(ctx, st.Root, base); err != nil {
			return nil, err
		}
		revs = base + "..HEAD"
	}
	out, err := g.run(ctx, st.Root, append(args, "--end-of-options", revs, "--")...)
	if err != nil {
		return nil, err
	}
	return parseLog(out)
}

// verify checks that rev names a commit.
func (g *gitCLI) verify(ctx context.Context, dir, rev string) error {
	_, err := g.run(ctx, dir, "rev-parse", "--verify", "--quiet", "--end-of-options", rev+"^{commit}")
	if exitCode(err) == 1 {
		return fmt.Errorf("%s: %w", rev, workspace.ErrUnknownRevision)
	}
	return err
}

func parseLog(out string) ([]workspace.Commit, error) {
	var commits []workspace.Commit
	for record := range strings.SplitSeq(out, recordSep) {
		record = strings.TrimLeft(record, "\n")
		if record == "" {
			continue
		}
		fields := strings.SplitN(record, fieldSep, 4)
		if len(fields) != 4 {
			return nil, fmt.Errorf("read the commit %q", record)
		}
		seconds, err := strconv.ParseInt(fields[2], 10, 64)
		if err != nil {
			return nil, fmt.Errorf("read the time of the commit %s: %w", fields[0], err)
		}
		commits = append(commits, workspace.Commit{
			SHA:      fields[0],
			ShortSHA: fields[1],
			Time:     time.Unix(seconds, 0).UTC(),
			Subject:  fields[3],
		})
	}
	return commits, nil
}
