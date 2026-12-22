package session

import (
	"context"
	"os"
	"path/filepath"
	"time"
)

// FolderTimeout bounds the resolution of one folder: a mount that sleeps or went stale may hold it
// for long.
const FolderTimeout = 2 * time.Second

// ResolveFolder returns a folder as the agent and git name it, through its symbolic links: /tmp is
// /private/tmp on macOS, and a session named after the link would miss its project and its paths.
// A folder that cannot be resolved, as one gone, is kept as given; no folder stays none.
func ResolveFolder(cwd string) string {
	if cwd == "" {
		return ""
	}
	resolved, err := filepath.EvalSymlinks(cwd)
	if err != nil {
		return filepath.Clean(cwd)
	}
	return resolved
}

// ResolveFolderWithin is ResolveFolder bounded by timeout and ctx, for a caller that must not
// stall on a sleeping mount: past either, it returns the folder as given, and false.
func ResolveFolderWithin(ctx context.Context, cwd string, timeout time.Duration) (string, bool) {
	return resolveWithin(ctx, cwd, timeout, ResolveFolder)
}

// FindFolder returns a folder as ResolveFolder does, and whether it is there: not one that is gone, that
// is no directory, or that takes longer than FolderTimeout to answer, as on a sleeping mount.
func FindFolder(ctx context.Context, folder string) (string, bool) {
	found, ok := resolveWithin(ctx, folder, FolderTimeout, func(folder string) string {
		resolved := ResolveFolder(folder)
		if info, err := os.Stat(resolved); err != nil || !info.IsDir() {
			return ""
		}
		return resolved
	})
	return found, ok && found != ""
}

func resolveWithin(ctx context.Context, cwd string, timeout time.Duration, resolve func(string) string) (string, bool) {
	if cwd == "" {
		return "", true
	}
	if ctx.Err() != nil {
		return cwd, false
	}
	resolved := make(chan string, 1)
	go func() { resolved <- resolve(cwd) }()
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case got := <-resolved:
		return got, true
	case <-timer.C:
		return cwd, false
	case <-ctx.Done():
		return cwd, false
	}
}
