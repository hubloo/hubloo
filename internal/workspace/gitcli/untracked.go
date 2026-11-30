package gitcli

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	"github.com/hubloo/hubloo/internal/workspace"
)

const (
	// maxUntrackedSize is the largest untracked file whose lines are counted: a bigger one is a
	// build output or a dump, counted as a binary file, rather than read on every refresh.
	maxUntrackedSize = 8 << 20
	// maxUntrackedFiles is how many untracked files are counted at most: past that, the
	// folder holds something that should be ignored, and the count is only a hint anyway.
	maxUntrackedFiles = 2000
)

// fileKey tells whether an untracked file changed since its lines were counted.
type fileKey struct {
	size  int64
	mtime time.Time
}

type counted struct {
	key   fileKey
	lines int
}

// lineCounter counts the lines of the untracked files of each repository, reading only the files
// that changed since the last count.
type lineCounter struct {
	mu    sync.Mutex
	roots map[string]map[string]counted
}

func newLineCounter() *lineCounter {
	return &lineCounter{roots: map[string]map[string]counted{}}
}

// count sums the lines of the untracked files names of the repository at root, within the
// deadline of ctx. The counts of the files no longer untracked are forgotten.
func (c *lineCounter) count(ctx context.Context, root string, names []string) (int, error) {
	c.mu.Lock()
	previous := c.roots[root]
	c.mu.Unlock()
	next := make(map[string]counted, min(len(names), maxUntrackedFiles))
	// Out of time, the files counted so far are kept, so that the next count goes further.
	keep := func(rest []string) {
		for _, name := range rest {
			if entry, ok := previous[name]; ok {
				next[name] = entry
			}
		}
		c.mu.Lock()
		c.roots[root] = next
		c.mu.Unlock()
	}
	names = names[:min(len(names), maxUntrackedFiles)]
	total := 0
	for i, name := range names {
		if err := ctx.Err(); err != nil {
			keep(names[i:])
			return 0, countError(err)
		}
		path := filepath.Join(root, name)
		info, err := os.Lstat(path)
		if err != nil || !info.Mode().IsRegular() {
			continue
		}
		key := fileKey{size: info.Size(), mtime: info.ModTime()}
		entry, ok := previous[name]
		if !ok || entry.key != key {
			lines, err := fileLines(ctx, path)
			if err != nil {
				keep(names[i:])
				return 0, err
			}
			entry = counted{key: key, lines: lines}
		}
		next[name] = entry
		total += entry.lines
	}
	keep(nil)
	return total, nil
}

func countError(err error) error {
	if errors.Is(err, context.DeadlineExceeded) {
		return fmt.Errorf("count the untracked lines: %w: %w", workspace.ErrGitTimeout, err)
	}
	return fmt.Errorf("count the untracked lines: %w", err)
}

// fileLines counts the lines of an untracked file; anything but a regular file, and a file too
// big or unreadable, counts none, as a binary file does.
func fileLines(ctx context.Context, path string) (int, error) {
	// The file may have been replaced since git listed it: opening without blocking and
	// checking what was opened keeps a named pipe from hanging the count.
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK, 0) //nolint:gosec // a file git lists in the working tree
	if err != nil {
		return 0, nil //nolint:nilerr // an unreadable file shows no lines in a diff either
	}
	defer func() { _ = f.Close() }()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() > maxUntrackedSize {
		return 0, nil //nolint:nilerr // shows no lines in a diff either
	}
	n, err := countLines(ctxReader{ctx: ctx, r: io.LimitReader(f, maxUntrackedSize)})
	if ctx.Err() != nil {
		return 0, countError(ctx.Err())
	}
	if err != nil {
		return 0, nil //nolint:nilerr // a file that fails to read shows no lines either
	}
	return n, nil
}

// ctxReader stops reading once its context is done.
type ctxReader struct {
	ctx context.Context //nolint:containedctx // bounds the reads of one count
	r   io.Reader
}

func (r ctxReader) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err //nolint:wrapcheck // read back by fileLines
	}
	return r.r.Read(p) //nolint:wrapcheck // a plain reader
}
