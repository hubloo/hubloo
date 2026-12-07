package gitcli

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/hubloo/hubloo/internal/workspace"
)

// noMergeBase is the exit code of git merge-base for two commits with no common ancestor.
const noMergeBase = 1

func (g *gitCLI) Changes(ctx context.Context, folder string, paths ...string) (_ workspace.ChangedFiles, err error) {
	release, err := g.gates.enter(ctx, folder)
	if err != nil {
		return workspace.ChangedFiles{}, err
	}
	defer func() { release(err) }()
	return g.changes(ctx, folder, paths)
}

func (g *gitCLI) changes(ctx context.Context, folder string, paths []string) (workspace.ChangedFiles, error) {
	var none workspace.ChangedFiles
	st, err := g.locate(ctx, folder)
	if err != nil {
		return none, err
	}
	if err := g.origin(ctx, &st, nil); err != nil {
		return none, err
	}
	filters, err := g.filtersOf(ctx, st.Root)
	if err != nil {
		return none, err
	}
	base, err := g.changesBase(ctx, st)
	if err != nil {
		return none, err
	}
	// The comparison is with the working tree, so that it holds the commits of the branch and
	// the uncommitted changes, staged or not.
	diff := func(spec []string, args ...string) (string, error) {
		full := []string{"diff", "--no-ext-diff", "--no-textconv", "--ignore-submodules=dirty", "--find-renames"}
		full = append(append(full, args...), "--end-of-options", base, "--")
		return g.runWith(ctx, st.Root, -1, filters, append(full, spec...)...)
	}
	spec := pathspec(paths)
	names, err := diff(spec, "--name-status", "-z")
	if err != nil {
		return none, err
	}
	numstat, err := diff(spec, "--numstat", "-z")
	if err != nil {
		return none, err
	}
	files, err := parseNameStatus(names)
	if err != nil {
		return none, err
	}
	counts, err := parseNumstatZ(numstat)
	if err != nil {
		return none, err
	}
	changed := workspace.ChangedFiles{Truncated: len(files) > workspace.MaxChangedFiles}
	for _, f := range files[:min(len(files), workspace.MaxChangedFiles)] {
		change := workspace.FileChange{Path: f.path, Status: f.status}
		if c, ok := counts[f.path]; ok && !c.binary {
			change.Added, change.Removed = c.added, c.removed
			if change.Diff, err = diff(pathspec(f.paths())); err != nil {
				return none, err
			}
		}
		changed.Files = append(changed.Files, change)
	}
	untracked, more, err := g.untrackedChanges(ctx, st.Root, filters, spec, workspace.MaxChangedFiles-len(changed.Files))
	if err != nil {
		return none, err
	}
	changed.Files = append(changed.Files, untracked...)
	changed.Truncated = changed.Truncated || more
	slices.SortStableFunc(changed.Files, func(a, b workspace.FileChange) int { return strings.Compare(a.Path, b.Path) })
	return changed, nil
}

// emptyTree is the tree of a repository before its first commit: what its files compare with.
func (g *gitCLI) emptyTree(ctx context.Context, root string) (string, error) {
	out, err := g.run(ctx, root, "hash-object", "-t", "tree", "--stdin")
	return strings.TrimSpace(out), err
}

// changesBase returns what the files compare with: the commit where the branch left the default
// branch of origin, else HEAD, else the empty tree before the first commit.
func (g *gitCLI) changesBase(ctx context.Context, st workspace.State) (string, error) {
	if _, err := g.run(ctx, st.Root, "rev-parse", "--verify", "--quiet", "HEAD"); exitCode(err) == 1 {
		return g.emptyTree(ctx, st.Root)
	} else if err != nil {
		return "", err
	}
	if st.DefaultBranch == "" {
		return "HEAD", nil
	}
	out, err := g.runExpecting(ctx, st.Root, noMergeBase, "merge-base", "HEAD", "refs/remotes/origin/"+st.DefaultBranch)
	if exitCode(err) == noMergeBase {
		return "HEAD", nil
	}
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(out), nil
}

// pathspec makes git read each path as a file or folder name, never as a pattern.
func pathspec(paths []string) []string {
	var spec []string
	for _, p := range paths {
		spec = append(spec, ":(literal)"+p)
	}
	return spec
}

// untrackedChanges lists the untracked files, ignored ones left out, as files of added lines, limit
// of them at most, and tells whether more are untracked. It writes their patches itself: git diff
// --no-index fails for a difference, and run gives no output of a failure.
func (g *gitCLI) untrackedChanges(
	ctx context.Context, root string, filters []workspace.GitSetting, spec []string, limit int,
) ([]workspace.FileChange, bool, error) {
	out, err := g.runWith(ctx, root, -1, filters, append([]string{"ls-files", "--others", "--exclude-standard", "-z", "--"}, spec...)...)
	if err != nil {
		return nil, false, err
	}
	var changes []workspace.FileChange
	for name := range strings.SplitSeq(out, "\x00") {
		if name == "" {
			continue
		}
		if len(changes) >= limit {
			return changes, true, nil
		}
		change := workspace.FileChange{Path: name, Status: workspace.StatusUntracked}
		read, err := bounded(ctx, g.timeout, "read "+name, func() newFile { return readNewFile(filepath.Join(root, name)) })
		if err != nil {
			return nil, false, err
		}
		if read.err != nil {
			return nil, false, read.err
		}
		if read.text != "" {
			change.Added, change.Diff = read.lines, newFilePatch(name, read)
		}
		changes = append(changes, change)
	}
	return changes, false, nil
}

// newFile is what the patch of an untracked file needs.
type newFile struct {
	text  string
	lines int
	mode  string
	err   error
}

// readNewFile reads path when it is a regular text file small enough to show; a link, a binary
// file and a large one have no text.
func readNewFile(path string) newFile {
	info, err := os.Lstat(path)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		// Deleted since git listed it.
		return newFile{}
	case err != nil:
		return newFile{err: err}
	case !info.Mode().IsRegular() || info.Size() > maxUntrackedSize:
		return newFile{}
	}
	data, err := os.ReadFile(path) //nolint:gosec // a file of the repository git listed
	if errors.Is(err, fs.ErrNotExist) {
		return newFile{}
	}
	if err != nil {
		return newFile{err: err}
	}
	if bytes.IndexByte(data, 0) >= 0 {
		return newFile{}
	}
	mode := "100644"
	if info.Mode()&0o100 != 0 {
		mode = "100755"
	}
	text := string(data)
	lines := strings.Count(text, "\n")
	if !strings.HasSuffix(text, "\n") {
		lines++
	}
	return newFile{text: text, lines: lines, mode: mode}
}

// newFilePatch writes the unified diff of a file that git does not know yet.
func newFilePatch(name string, f newFile) string {
	var b strings.Builder
	fmt.Fprintf(&b, "diff --git a/%[1]s b/%[1]s\nnew file mode %[2]s\n--- /dev/null\n+++ b/%[1]s\n@@ -0,0 +1,%[3]d @@\n", name, f.mode, f.lines)
	for line := range strings.Lines(f.text) {
		b.WriteString("+" + line)
		if !strings.HasSuffix(line, "\n") {
			b.WriteString("\n\\ No newline at end of file\n")
		}
	}
	return b.String()
}

// changedFile is a file of git diff --name-status.
type changedFile struct {
	path, old, status string
}

// paths returns the names the file had and has, to diff it as one change.
func (f changedFile) paths() []string {
	if f.old == "" {
		return []string{f.path}
	}
	return []string{f.old, f.path}
}

// parseNameStatus reads git diff --name-status -z: a status letter, then one path, or two for a
// rename.
func parseNameStatus(out string) ([]changedFile, error) {
	fields := strings.Split(out, "\x00")
	var files []changedFile
	for i := 0; i < len(fields) && fields[i] != ""; {
		code := fields[i]
		i++
		var f changedFile
		switch code[0] {
		case 'R', 'C':
			if i+1 >= len(fields) {
				return nil, fmt.Errorf("read the renamed file after %q", code)
			}
			f.old, f.path = fields[i], fields[i+1]
			i += 2
		default:
			if i >= len(fields) {
				return nil, fmt.Errorf("read the file after %q", code)
			}
			f.path = fields[i]
			i++
		}
		switch code[0] {
		case 'A':
			f.status = workspace.StatusAdded
		case 'D':
			f.status = workspace.StatusDeleted
		case 'R':
			f.status = workspace.StatusRenamed
		default:
			f.status = workspace.StatusModified
		}
		files = append(files, f)
	}
	return files, nil
}

// lineCount is the lines a file gained and lost; binary for a file git cannot count.
type lineCount struct {
	added, removed int
	binary         bool
}

// parseNumstatZ reads git diff --numstat -z into the counts of each file, by its new path. A
// renamed file is its counts, then an empty path, then the old and the new path.
func parseNumstatZ(out string) (map[string]lineCount, error) {
	fields := strings.Split(out, "\x00")
	counts := map[string]lineCount{}
	for i := 0; i < len(fields) && fields[i] != ""; i++ {
		parts := strings.SplitN(fields[i], "\t", 3)
		if len(parts) != 3 {
			return nil, fmt.Errorf("read the counts of %q", fields[i])
		}
		path := parts[2]
		if path == "" {
			if i+2 >= len(fields) {
				return nil, fmt.Errorf("read the renamed file of %q", fields[i])
			}
			path = fields[i+2]
			i += 2
		}
		var c lineCount
		if parts[0] == "-" || parts[1] == "-" {
			c.binary = true
		} else {
			var err error
			if c.added, err = strconv.Atoi(parts[0]); err != nil {
				return nil, fmt.Errorf("read the added lines of %q: %w", path, err)
			}
			if c.removed, err = strconv.Atoi(parts[1]); err != nil {
				return nil, fmt.Errorf("read the removed lines of %q: %w", path, err)
			}
		}
		counts[path] = c
	}
	return counts, nil
}
