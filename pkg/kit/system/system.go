// Package system finds and runs the executables of the machine. The packages that look for an
// executable depend on System so that their tests replace the machine with a fake.
package system

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"time"
)

// outputWaitDelay is how long Output waits for the stdout of an executable once ctx is done.
const outputWaitDelay = time.Second

// System is the part of the operating system the service asks about executables.
type System interface {
	// LookPath finds an executable named file in the directories of PATH.
	LookPath(file string) (string, error)
	// IsExecutable tells whether path is a regular file its owner may run.
	IsExecutable(path string) bool
	// EvalSymlinks returns path with every symbolic link resolved.
	EvalSymlinks(path string) (string, error)
	// Stat returns the stamp of the file at path, its links followed.
	Stat(path string) (Stamp, error)
	// Output runs the executable at path with args and returns what it wrote on stdout.
	Output(ctx context.Context, path string, args ...string) ([]byte, error)
	// Executable returns the path of the running program.
	Executable() (string, error)
	// HomeDir returns the home directory of the user.
	HomeDir() (string, error)
}

// Stamp tells two versions of a file apart without reading it: an install or an update of an
// executable changes its size or the time it was last modified, and a file put in its place, as an
// installer that renames a new copy over the old one does, changes its inode too.
type Stamp struct {
	// Size is the size of the file, in bytes.
	Size int64
	// ModTime is when the file was last modified.
	ModTime time.Time
	// Inode is the number of the file in its file system; zero where the platform does not say.
	Inode uint64
	// ChangeTime is when the file or its metadata last changed; zero where the platform does not
	// say.
	ChangeTime time.Time
}

type host struct{}

// New returns the System of the machine the process runs on.
func New() System {
	return host{}
}

func (host) LookPath(file string) (string, error) {
	path, err := exec.LookPath(file)
	if err != nil {
		return "", fmt.Errorf("look for %s in PATH: %w", file, err)
	}
	return path, nil
}

func (host) IsExecutable(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.Mode().IsRegular() && info.Mode().Perm()&0o100 != 0
}

func (host) EvalSymlinks(path string) (string, error) {
	resolved, err := filepath.EvalSymlinks(path)
	if err != nil {
		return "", fmt.Errorf("resolve the links of %s: %w", path, err)
	}
	return resolved, nil
}

func (host) Stat(path string) (Stamp, error) {
	info, err := os.Stat(path)
	if err != nil {
		return Stamp{}, fmt.Errorf("stat %s: %w", path, err)
	}
	stamp := Stamp{Size: info.Size(), ModTime: info.ModTime()}
	stamp.Inode, stamp.ChangeTime = identity(info)
	return stamp, nil
}

func (host) Output(ctx context.Context, path string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, path, args...) //nolint:gosec // running what it is given is its purpose
	// A child of the executable that keeps its stdout open would otherwise hold Output past ctx.
	cmd.WaitDelay = outputWaitDelay
	out, err := cmd.Output()
	if err != nil {
		return out, fmt.Errorf("run %s: %w", path, err)
	}
	return out, nil
}

func (host) Executable() (string, error) {
	path, err := os.Executable()
	if err != nil {
		return "", fmt.Errorf("find the running program: %w", err)
	}
	return path, nil
}

func (host) HomeDir() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", fmt.Errorf("find the home directory: %w", err)
	}
	return home, nil
}
