// Package osfs holds the files of the artefacts in a folder of the data directory of the service.
package osfs

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"

	"github.com/google/uuid"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/datadir"
	"github.com/hubloo/hubloo/internal/task"
)

// Folder is the folder of the files in the data directory.
const Folder = "artefacts"

// partial ends the name of a file while it is written.
const partial = ".partial"

// Module provides the Files of the data directory.
var Module = fx.Module("task.osfs", fx.Provide(func(held datadir.Lock) task.Files { return New(filepath.Join(held.Dir, Folder)) }))

// extension is an extension a file keeps: what tells the programs of the machine how to open it.
var extension = regexp.MustCompile(`^\.[a-zA-Z0-9]{1,16}$`)

type files struct {
	root string
}

// New returns the Files held in the folder root, made with the first of them.
func New(root string) task.Files {
	return &files{root: root}
}

// folder names the folder of the files of a task: a UUID drawn from its identifier, so that the disk
// names no task.
func folder(taskID string) string {
	return uuid.NewSHA1(uuid.Nil, []byte(taskID)).String()
}

func (f *files) Write(ctx context.Context, taskID, name string, r io.Reader) (file task.File, err error) {
	drawn, err := uuid.NewRandom()
	if err != nil {
		return task.File{}, fmt.Errorf("name a file: %w", err)
	}
	ext := strings.ToLower(filepath.Ext(name))
	if !extension.MatchString(ext) {
		ext = ""
	}
	file.Name = filepath.Join(folder(taskID), drawn.String()+ext)
	path := f.Path(file.Name)
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return task.File{}, fmt.Errorf("make the folder of a task: %w", err)
	}
	out, err := os.OpenFile(path+partial, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600) //nolint:gosec // a path of the data directory
	if err != nil {
		return task.File{}, fmt.Errorf("create a file: %w", err)
	}
	defer func() {
		if err != nil {
			_ = out.Close()
			_ = os.Remove(path + partial)
		}
	}()
	if file.Size, err = io.Copy(out, reader{ctx: ctx, r: r}); err != nil {
		return task.File{}, fmt.Errorf("write a file: %w", err)
	}
	if err := errors.Join(out.Sync(), out.Close()); err != nil {
		return task.File{}, fmt.Errorf("write a file: %w", err)
	}
	if err := os.Rename(path+partial, path); err != nil {
		return task.File{}, fmt.Errorf("keep a file: %w", err)
	}
	return file, nil
}

// reader reads r until ctx is done.
type reader struct {
	ctx context.Context //nolint:containedctx // bounds one copy
	r   io.Reader
}

func (r reader) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err //nolint:wrapcheck // wrapped by the write
	}
	return r.r.Read(p) //nolint:wrapcheck // io.EOF must stay itself
}

// Open never blocks on a named pipe, which nobody may write.
func (f *files) Open(path string) (io.ReadCloser, error) {
	if !filepath.IsAbs(path) {
		return nil, task.ErrNoFile
	}
	in, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK, 0) //nolint:gosec // a file its user, or their agent, names
	if err != nil {
		return nil, fmt.Errorf("%w: %w", task.ErrNoFile, err)
	}
	if info, err := in.Stat(); err != nil || !info.Mode().IsRegular() {
		_ = in.Close()
		return nil, task.ErrNoFile
	}
	return in, nil
}

func (f *files) Path(name string) string { return filepath.Join(f.root, name) }

func (f *files) Remove(name string) error {
	if err := os.Remove(f.Path(name)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return fmt.Errorf("remove a file: %w", err)
	}
	return nil
}

func (f *files) RemoveTask(taskID string) error {
	if err := os.RemoveAll(f.Path(folder(taskID))); err != nil {
		return fmt.Errorf("remove the files of a task: %w", err)
	}
	return nil
}

func (f *files) Sweep(ctx context.Context, known []string) (int, error) {
	keep := make(map[string]bool, len(known))
	for _, name := range known {
		keep[name] = true
	}
	folders, err := os.ReadDir(f.root)
	if errors.Is(err, fs.ErrNotExist) {
		return 0, nil
	}
	if err != nil {
		return 0, fmt.Errorf("list the files: %w", err)
	}
	removed := 0
	for _, dir := range folders {
		if err := ctx.Err(); err != nil {
			return removed, fmt.Errorf("sweep the files: %w", err)
		}
		if !dir.IsDir() {
			continue
		}
		entries, err := os.ReadDir(f.Path(dir.Name()))
		if err != nil {
			return removed, fmt.Errorf("list the files of a task: %w", err)
		}
		left := len(entries)
		for _, entry := range entries {
			name := filepath.Join(dir.Name(), entry.Name())
			if keep[name] || entry.IsDir() {
				continue
			}
			if err := f.Remove(name); err != nil {
				return removed, err
			}
			removed, left = removed+1, left-1
		}
		if left == 0 {
			_ = os.Remove(f.Path(dir.Name()))
		}
	}
	return removed, nil
}
