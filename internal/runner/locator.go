package runner

import (
	"context"
	"fmt"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// executableName is the name the runner is built and shipped under.
const executableName = "hubloo-runner"

// versionLine is what `hubloo-runner --version` prints: its version, then the version of Claude
// Code it was tested with.
var versionLine = regexp.MustCompile(`^hubloo-runner (\S+) \(claude code (\S+)\)$`)

type executableLocator struct {
	configured string
	sys        system.System
}

// NewLocator returns the Locator of the runner chosen by the configuration on the given system.
func NewLocator(cfg config.Config, sys system.System) Locator {
	return &executableLocator{configured: cfg.RunnerPath, sys: sys}
}

// Locate takes the configured runner when there is one; otherwise the runner shipped next to the
// running program, so that an install never picks up a stray runner of another version, then the
// one in PATH.
func (l *executableLocator) Locate(context.Context) (string, error) {
	if l.configured != "" {
		return l.configuredPath()
	}
	if program, err := l.sys.Executable(); err == nil {
		beside := filepath.Join(filepath.Dir(program), executableName)
		if l.sys.IsExecutable(beside) {
			return beside, nil
		}
	}
	if path, err := l.sys.LookPath(executableName); err == nil {
		return path, nil
	}
	return "", fmt.Errorf("look for %s next to the service and in PATH: %w", executableName, ErrNotFound)
}

func (l *executableLocator) configuredPath() (string, error) {
	if !strings.ContainsRune(l.configured, filepath.Separator) {
		path, err := l.sys.LookPath(l.configured)
		if err != nil {
			return "", fmt.Errorf("look for the configured runner %s in PATH: %w", l.configured, ErrNotFound)
		}
		return path, nil
	}
	if !l.sys.IsExecutable(l.configured) {
		return "", fmt.Errorf("the configured runner %s is not an executable: %w", l.configured, ErrNotFound)
	}
	return l.configured, nil
}

func (l *executableLocator) Inspect(ctx context.Context) (Info, error) {
	path, err := l.Locate(ctx)
	if err != nil {
		return Info{}, err
	}
	out, err := l.sys.Output(ctx, path, "--version")
	if err != nil {
		return Info{Path: path}, fmt.Errorf("read the versions of the runner: %w: %w", ErrVersionUnreadable, err)
	}
	match := versionLine.FindStringSubmatch(strings.TrimSpace(string(out)))
	if match == nil {
		return Info{Path: path}, fmt.Errorf("parse the versions the runner printed: %w", ErrVersionUnreadable)
	}
	return Info{Path: path, Version: match[1], ClaudeCodeVersion: match[2]}, nil
}
