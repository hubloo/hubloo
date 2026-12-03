// Package directory lists the directories of the disk of the machine, for the app to browse it
// where it cannot open a picker of the system, as on a remote machine. The disk is the machine's,
// shared by every user the service serves.
package directory

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"strings"
)

var (
	// ErrInvalidPath is returned for a path that is neither empty nor absolute and clean.
	ErrInvalidPath = errors.New("INVALID_PATH")
	// ErrNotFound is returned for a path where no directory is.
	ErrNotFound = errors.New("DIRECTORY_NOT_FOUND")
	// ErrNotDirectory is returned for a path that holds something else than a directory.
	ErrNotDirectory = errors.New("NOT_A_DIRECTORY")
	// ErrPermissionDenied is returned for a directory the account of the service may not read.
	ErrPermissionDenied = errors.New("PERMISSION_DENIED")
)

// Directory is a directory inside the one listed.
type Directory struct {
	// Name is its name in the directory listed.
	Name string
	// Path is its absolute path: the path listed joined with its name, a link left as it is.
	Path string
}

// Listing is a directory and the directories inside it.
type Listing struct {
	// Path is the absolute path listed.
	Path string
	// Directories are the directories inside it, in the byte order of their names.
	Directories []Directory
}

// Disk reads the directories of the disk of the machine.
type Disk interface {
	// List returns the directories inside path, an absolute and clean path, or inside the home of
	// the account of the service when path is empty: in the byte order of their names, without
	// the names that start with a dot, the symbolic links that lead to a directory included. It
	// fails with ErrInvalidPath for any other path, ErrNotFound where no directory is,
	// ErrNotDirectory for something else than a directory, ErrPermissionDenied for a directory the
	// account may not read, and the error of ctx once it is done.
	List(ctx context.Context, path string) (Listing, error)
}

// CheckPath refuses, with ErrInvalidPath, a path that is not absolute and clean: a directory is
// named by one spelling only, the one its listing gave.
func CheckPath(path string) error {
	if !filepath.IsAbs(path) || filepath.Clean(path) != path || strings.ContainsRune(path, 0) {
		return fmt.Errorf("%q: %w", path, ErrInvalidPath)
	}
	return nil
}
