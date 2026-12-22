package task

import (
	"context"
	"errors"
	"io"
)

// ErrNoFile is returned for a path of the machine that leads to no file that can be read.
var ErrNoFile = errors.New("NO_FILE")

// File is a file Files holds.
type File struct {
	// Name is the name Files gives it, which says nothing of what it holds.
	Name string
	// Size is its size, in bytes.
	Size int64
}

// Files holds the bytes of the artefacts, beside the database: the files of a task at the top stand
// together, under names drawn at random that keep the extension of the file added, so that a
// program of the machine opens them by their path.
type Files interface {
	// Write writes what r reads as a new file of the task at the top taskID, named after no part of
	// name but its extension. A write that fails, or whose ctx is done, leaves nothing.
	Write(ctx context.Context, taskID, name string, r io.Reader) (File, error)
	// Open opens a file of the machine by its absolute path, for Write to copy it. It fails with
	// ErrNoFile for what is not a file that can be read, as a folder or one that is not there.
	Open(path string) (io.ReadCloser, error)
	// Path returns the absolute path of a file by its name.
	Path(name string) string
	// Remove deletes a file; one already gone is no error.
	Remove(name string) error
	// RemoveTask deletes every file of the task at the top taskID; a task without files is no error.
	RemoveTask(taskID string) error
	// Sweep deletes the files whose names are not among known, which a write or a deletion cut short
	// left behind, and returns how many it deleted.
	Sweep(ctx context.Context, known []string) (int, error)
}
