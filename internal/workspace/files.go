package workspace

import (
	"bufio"
	"bytes"
	"cmp"
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

const (
	// DefaultLimit is how many suggestions a search returns when it asks for none in particular.
	DefaultLimit = 50
	// MaxLimit is the most suggestions a search returns.
	MaxLimit = 500
	// DefaultTimeout bounds a search that comes without a deadline.
	DefaultTimeout = 2 * time.Second
	// maxScanned is how many files of a folder a search reads at most: past it, a folder is too
	// large to list on each keystroke, and the files it holds after are not suggested.
	maxScanned = 100_000
	// gitWaitDelay is how long git may keep its output open once the search is over.
	gitWaitDelay = 100 * time.Millisecond
)

// ErrNotAFolder is returned when the folder to search is not an absolute path to a folder.
var ErrNotAFolder = errors.New("WORKSPACE_NOT_A_FOLDER")

// SuggestFiles returns the files and folders of dir whose path matches query, the best matches
// first, limit at most (DefaultLimit when 0, MaxLimit at most). A path matches when it starts
// with query, holds it, or holds its characters in order, ignoring case; an empty query matches
// every path, the shortest first. In a git repository, the files git ignores are left out. The
// paths are relative to dir and never leave it: links are listed, never followed. The search
// stops at the deadline of ctx, or after DefaultTimeout when it has none, with the matches found
// so far.
func SuggestFiles(ctx context.Context, dir, query string, limit int) ([]*hubloov1.FileSuggestion, error) {
	if !filepath.IsAbs(dir) {
		return nil, fmt.Errorf("%w: %s", ErrNotAFolder, dir)
	}
	if info, err := os.Stat(dir); err != nil || !info.IsDir() {
		return nil, fmt.Errorf("%w: %s", ErrNotAFolder, dir)
	}
	if limit <= 0 {
		limit = DefaultLimit
	}
	limit = min(limit, MaxLimit)
	if _, ok := ctx.Deadline(); !ok {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, DefaultTimeout)
		defer cancel()
	}
	files, err := gitFiles(ctx, dir)
	if err != nil {
		files = walkFiles(ctx, dir)
	}
	return best(entries(files), strings.ToLower(query), limit), nil
}

// gitFiles lists the files of dir that git tracks or would track, relative to dir; an error when
// dir is in no repository or git is missing.
func gitFiles(ctx context.Context, dir string) ([]string, error) {
	cmd := exec.CommandContext(ctx, "git", "ls-files", "--cached", "--others", "--exclude-standard", "-z")
	cmd.Dir = dir
	// The settings of the repository could make git run a program of its own, or hold the output
	// open past the end of git.
	cmd.Env = GitEnvironment(cmd.Environ())
	cmd.WaitDelay = gitWaitDelay
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, fmt.Errorf("read the output of git: %w", err)
	}
	if err := cmd.Start(); err != nil {
		return nil, fmt.Errorf("run git: %w", err)
	}
	// Closing the output at the deadline ends the read, even when something git started keeps it
	// open.
	stopClosing := context.AfterFunc(ctx, func() { _ = stdout.Close() })
	defer stopClosing()
	var files []string
	scanner := bufio.NewScanner(stdout)
	scanner.Split(splitNull)
	for len(files) < maxScanned && scanner.Scan() {
		files = append(files, scanner.Text())
	}
	cut := len(files) == maxScanned
	select {
	case <-ctx.Done():
		cut = true
	default:
	}
	if cut {
		// What was read is kept: git need not finish.
		_ = cmd.Cancel()
		_ = cmd.Wait()
		return files, nil
	}
	if err := cmd.Wait(); err != nil {
		return nil, fmt.Errorf("list the files of %s with git: %w", dir, err)
	}
	return files, nil
}

// splitNull splits the output of git -z at its NUL bytes.
func splitNull(data []byte, atEOF bool) (int, []byte, error) {
	if i := bytes.IndexByte(data, 0); i >= 0 {
		return i + 1, data[:i], nil
	}
	if atEOF && len(data) > 0 {
		return len(data), data, nil
	}
	return 0, nil, nil
}

// walkFiles lists the files of dir outside a repository, relative to dir, leaving out the
// folders of git; WalkDir lists a link without following it.
func walkFiles(ctx context.Context, dir string) []string {
	var files []string
	_ = filepath.WalkDir(dir, func(file string, entry fs.DirEntry, err error) error {
		if ctx.Err() != nil || len(files) >= maxScanned {
			return filepath.SkipAll
		}
		if err != nil {
			return nil //nolint:nilerr // a folder that cannot be read is left out, the rest still listed
		}
		if entry.IsDir() {
			if entry.Name() == ".git" {
				return filepath.SkipDir
			}
			return nil
		}
		if rel, err := filepath.Rel(dir, file); err == nil {
			files = append(files, filepath.ToSlash(rel))
		}
		return nil
	})
	return files
}

// entries are the files and the folders that hold them, each once, with slashes; a path that
// would leave the folder is dropped.
func entries(files []string) []*hubloov1.FileSuggestion {
	seen := map[string]bool{}
	var out []*hubloov1.FileSuggestion
	for _, file := range files {
		file = path.Clean(filepath.ToSlash(file))
		if !filepath.IsLocal(file) || seen[file] {
			continue
		}
		seen[file] = true
		out = append(out, &hubloov1.FileSuggestion{Path: file})
		for parent := path.Dir(file); parent != "."; parent = path.Dir(parent) {
			if seen[parent+"/"] {
				break
			}
			seen[parent+"/"] = true
			out = append(out, &hubloov1.FileSuggestion{Path: parent, Directory: true})
		}
	}
	return out
}

type scored struct {
	entry *hubloov1.FileSuggestion
	score int
}

// best returns the limit entries that match query best: a path that starts with it, then a name
// that does, then a path that holds it, then one that holds its characters in order, the fewer
// gaps the better; the shorter path, then the first in order, breaks the ties.
func best(all []*hubloov1.FileSuggestion, query string, limit int) []*hubloov1.FileSuggestion {
	var matches []scored
	for _, entry := range all {
		if score, ok := match(strings.ToLower(entry.GetPath()), query); ok {
			matches = append(matches, scored{entry: entry, score: score})
		}
	}
	slices.SortStableFunc(matches, func(a, b scored) int {
		return cmp.Or(
			cmp.Compare(a.score, b.score),
			cmp.Compare(len(a.entry.GetPath()), len(b.entry.GetPath())),
			strings.Compare(a.entry.GetPath(), b.entry.GetPath()),
		)
	})
	out := make([]*hubloov1.FileSuggestion, 0, min(limit, len(matches)))
	for _, m := range matches[:min(limit, len(matches))] {
		out = append(out, m.entry)
	}
	return out
}

// match scores how well file matches query, lower is better.
func match(file, query string) (int, bool) {
	switch {
	case strings.HasPrefix(file, query):
		return 0, true
	case strings.HasPrefix(path.Base(file), query):
		return 1, true
	case strings.Contains(file, query):
		return 2, true
	}
	gaps, last := 0, -1
	for _, r := range query {
		i := strings.IndexRune(file[last+1:], r)
		if i < 0 {
			return 0, false
		}
		if last >= 0 && i > 0 {
			gaps++
		}
		last += i + len(string(r))
	}
	return 3 + gaps, true
}
