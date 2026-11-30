// Package datadir holds the data directory of the service for the life of its process: one
// service per data directory, so two never share a key, a database or a socket.
package datadir

import (
	"context"
	"errors"
	"fmt"
	"os"

	"go.uber.org/fx"
	"golang.org/x/sys/unix"

	"github.com/hubloo/hubloo/internal/config"
)

// ErrServiceRunning is returned when another service already holds the data directory.
var ErrServiceRunning = errors.New("SERVICE_RUNNING")

// Module provides the Lock of the data directory of the configuration. Every module that reads or
// writes the data directory depends on the Lock, so it is taken before any of them runs; its hook,
// appended first, releases it after every other module stopped.
var Module = fx.Module("datadir", fx.Provide(New))

// Lock is the proof that this process holds the data directory. Its value carries nothing: the
// modules that touch the directory depend on it to be built after it.
type Lock struct {
	// Dir is the data directory held.
	Dir string
}

// New creates the data directory for its owner only, tightens it when it already exists, and
// locks it without waiting, failing with ErrServiceRunning when another process holds it. The lock
// is released when lc stops, and by the kernel when the process dies.
func New(lc fx.Lifecycle, cfg config.Config) (Lock, error) {
	f, err := acquire(cfg.DataDir, cfg.LockPath())
	if err != nil {
		return Lock{}, err
	}
	lc.Append(fx.Hook{OnStop: func(context.Context) error {
		if err := f.Close(); err != nil {
			return fmt.Errorf("release the data directory: %w", err)
		}
		return nil
	}})
	return Lock{Dir: cfg.DataDir}, nil
}

// acquire creates dir for its owner only and locks the file at path inside it, until the returned
// file is closed.
func acquire(dir, path string) (*os.File, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("create the data directory: %w", err)
	}
	// MkdirAll keeps the mode of a directory that already exists, created by hand or by an older
	// build.
	if err := os.Chmod(dir, 0o700); err != nil { //nolint:gosec // a directory needs its execute bit
		return nil, fmt.Errorf("restrict the data directory to its owner: %w", err)
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600) //nolint:gosec // the path comes from the configuration
	if err != nil {
		return nil, fmt.Errorf("open the lock of the data directory: %w", err)
	}
	if err := unix.Flock(int(f.Fd()), unix.LOCK_EX|unix.LOCK_NB); err != nil {
		_ = f.Close()
		if errors.Is(err, unix.EWOULDBLOCK) {
			return nil, fmt.Errorf("another hubloo service is running on %s: %w", dir, ErrServiceRunning)
		}
		return nil, fmt.Errorf("lock the data directory: %w", err)
	}
	return f, nil
}
