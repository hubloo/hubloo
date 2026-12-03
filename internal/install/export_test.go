package install

import (
	"context"
	"time"

	"github.com/hubloo/hubloo/pkg/kit/system"
)

// NewInstallerOn returns the Installer NewInstaller returns, as on the system goos, waiting for the
// service at most timeout.
func NewInstallerOn(manager ServiceManager, sys system.System, home, goos string, timeout time.Duration) Installer {
	return &installer{manager: manager, sys: sys, home: home, goos: goos, timeout: timeout, poll: time.Millisecond}
}

// WaitListening exposes waitListening and logMark to the tests.
func WaitListening(ctx context.Context, path string, network bool, write func()) ([]string, error) {
	from, err := logMark(path)
	if err != nil {
		return nil, err
	}
	write()
	return waitListening(ctx, path, from, network, time.Millisecond)
}
