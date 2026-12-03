// Package osfs reads the directories of the disk through the file system of the operating system.
package osfs

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"syscall"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/directory"
)

// Module provides the Disk of the machine.
var Module = fx.Module("directory.osfs", fx.Provide(New))

// errNoHome is returned for the home when the account of the service has none known.
var errNoHome = errors.New("the home directory of the account of the service is unknown")

type disk struct {
	home string
	// read lists a directory, on the file system unless a test stands in for it.
	read func(path string) (directory.Listing, error)
}

// New returns the Disk of the machine, whose home is the one of the account of the service.
func New(cfg config.Config) directory.Disk {
	return NewWithHome(cfg.HomeDir)
}

// NewWithHome returns the Disk whose home is home; an empty or relative one is unknown.
func NewWithHome(home string) directory.Disk {
	return &disk{home: home, read: read}
}

func (d *disk) List(ctx context.Context, path string) (directory.Listing, error) {
	if err := ctx.Err(); err != nil {
		return directory.Listing{}, fmt.Errorf("list %s: %w", path, err)
	}
	if path == "" {
		if !filepath.IsAbs(d.home) {
			return directory.Listing{}, errNoHome
		}
		path = filepath.Clean(d.home)
	}
	if err := directory.CheckPath(path); err != nil {
		return directory.Listing{}, err //nolint:wrapcheck // names the path already
	}
	// A mount that sleeps or went stale may hold the file system for long: the listing goes on
	// apart, and List answers once ctx is done. What it reads meanwhile is thrown away.
	type result struct {
		listing directory.Listing
		err     error
	}
	done := make(chan result, 1)
	go func() {
		listing, err := d.read(path)
		done <- result{listing, err}
	}()
	select {
	case r := <-done:
		return r.listing, r.err
	case <-ctx.Done():
		return directory.Listing{}, fmt.Errorf("list %s: %w", path, ctx.Err())
	}
}

// read lists the directories inside path, an absolute and clean path.
func read(path string) (directory.Listing, error) {
	// Stat follows the links: a path that leads to a directory is listed under the path given.
	info, err := os.Stat(path)
	if err != nil {
		return directory.Listing{}, fmt.Errorf("list %s: %w", path, classify(err))
	}
	if !info.IsDir() {
		return directory.Listing{}, fmt.Errorf("list %s: %w", path, directory.ErrNotDirectory)
	}
	// ReadDir returns the entries in the byte order of their names.
	entries, err := os.ReadDir(path)
	if err != nil {
		return directory.Listing{}, fmt.Errorf("list %s: %w", path, classify(err))
	}
	listing := directory.Listing{Path: path, Directories: make([]directory.Directory, 0, len(entries))}
	for _, entry := range entries {
		name := entry.Name()
		full := filepath.Join(path, name)
		if strings.HasPrefix(name, ".") || !leadsToDirectory(entry, full) {
			continue
		}
		listing.Directories = append(listing.Directories, directory.Directory{Name: name, Path: full})
	}
	return listing, nil
}

// leadsToDirectory tells whether an entry is a directory, or a link that leads to one; a link
// broken, looping or leading where the account may not look does not.
func leadsToDirectory(entry fs.DirEntry, path string) bool {
	if entry.IsDir() {
		return true
	}
	if entry.Type()&fs.ModeSymlink == 0 {
		return false
	}
	info, err := os.Stat(path)
	return err == nil && info.IsDir()
}

// classify gives an error of the file system the error of the domain it means; a path that goes
// through a file, or through links that loop, leads to no directory.
func classify(err error) error {
	switch {
	case errors.Is(err, fs.ErrPermission):
		return fmt.Errorf("%w: %w", directory.ErrPermissionDenied, err)
	case errors.Is(err, fs.ErrNotExist), errors.Is(err, syscall.ENOTDIR), errors.Is(err, syscall.ELOOP):
		return fmt.Errorf("%w: %w", directory.ErrNotFound, err)
	default:
		return err
	}
}
