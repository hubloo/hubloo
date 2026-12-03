// Package launchd defines the jobs of an account as LaunchAgents: a property list in
// ~/Library/LaunchAgents, which launchd loads at each login, loaded into the graphical session of
// the account with launchctl.
package launchd

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/hubloo/hubloo/internal/install"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// Launchctl is the launchctl of macOS.
const Launchctl = "/bin/launchctl"

// The exit statuses of launchctl for a job it does not hold: print, kill and kickstart say 113,
// "Could not find service", and bootout 3, "No such process", as kill does for a job whose program
// does not run.
const (
	exitNotFound  = 113
	exitNoProcess = 3
	// exitInProgress is bootout saying the job is still stopping.
	exitInProgress = 36
)

const (
	// stopTimeout bounds the wait for a job to be unloaded.
	stopTimeout = 30 * time.Second
	// stopPoll is how often the job is looked for while it stops.
	stopPoll = 100 * time.Millisecond
)

type agents struct {
	dir       string
	domain    string
	launchctl string
	sys       system.System
	poll      time.Duration
	timeout   time.Duration
}

// New returns the ServiceManager of the LaunchAgents of the account of uid, whose home is home.
func New(home string, uid int, sys system.System) install.ServiceManager {
	return NewWith(Launchctl, home, uid, sys)
}

// NewWith returns the ServiceManager New returns, driving launchd with the launchctl at path.
func NewWith(launchctl, home string, uid int, sys system.System) install.ServiceManager {
	return &agents{
		dir:       filepath.Join(home, "Library", "LaunchAgents"),
		domain:    "gui/" + strconv.Itoa(uid),
		launchctl: launchctl,
		sys:       sys,
		poll:      stopPoll,
		timeout:   stopTimeout,
	}
}

func (a *agents) Path(label string) string {
	return filepath.Join(a.dir, label+".plist")
}

func (a *agents) target(label string) string {
	return a.domain + "/" + label
}

func (a *agents) Define(_ context.Context, job install.Job) error {
	data, err := encode(job)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(a.dir, 0o755); err != nil { //nolint:gosec // launchd reads the folder
		return fmt.Errorf("create %s: %w", a.dir, err)
	}
	tmp, err := os.CreateTemp(a.dir, "."+job.Label+"-*")
	if err != nil {
		return fmt.Errorf("write the definition of %s: %w", job.Label, err)
	}
	defer func() { _ = os.Remove(tmp.Name()) }()
	_, err = tmp.Write(data)
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		// launchd refuses a definition others may write; it holds no secret.
		err = os.Chmod(tmp.Name(), 0o644) //nolint:gosec // launchd reads it
	}
	if err == nil {
		err = os.Rename(tmp.Name(), a.Path(job.Label))
	}
	if err != nil {
		return fmt.Errorf("write the definition of %s: %w", job.Label, err)
	}
	return nil
}

func (a *agents) Definition(_ context.Context, label string) (install.Job, error) {
	data, err := os.ReadFile(a.Path(label))
	if errors.Is(err, fs.ErrNotExist) {
		return install.Job{}, fmt.Errorf("no %s: %w", a.Path(label), install.ErrNotDefined)
	}
	if err != nil {
		return install.Job{}, fmt.Errorf("read the definition of %s: %w", label, err)
	}
	job, err := decode(data)
	if err != nil {
		return install.Job{}, fmt.Errorf("read %s: %w", a.Path(label), err)
	}
	return job, nil
}

func (a *agents) Undefine(_ context.Context, label string) error {
	if err := os.Remove(a.Path(label)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return fmt.Errorf("remove the definition of %s: %w", label, err)
	}
	return nil
}

func (a *agents) Start(ctx context.Context, label string) error {
	// A job disabled once, by launchctl disable or in System Settings, would never start.
	if _, err := a.run(ctx, "enable", a.target(label)); err != nil {
		return err
	}
	if _, err := a.run(ctx, "bootstrap", a.domain, a.Path(label)); err != nil {
		return fmt.Errorf("%w (is the account logged in to the graphical session of the Mac?)", err)
	}
	return nil
}

func (a *agents) Stop(ctx context.Context, label string) error {
	code, err := a.run(ctx, "bootout", a.target(label))
	switch {
	case code == exitNoProcess || code == exitNotFound:
		return nil
	case err != nil && code != exitInProgress:
		return err
	}
	// bootout may return while the job is still stopping, and bootstrap refuses a label still
	// loaded.
	deadline := time.Now().Add(a.timeout)
	for {
		registration, err := a.Registration(ctx, label)
		if err != nil || !registration.Loaded {
			return err
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("the job %s is still loaded %s after bootout", label, a.timeout)
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("wait for %s to stop: %w", label, ctx.Err())
		case <-time.After(a.poll):
		}
	}
}

// Terminate sends SIGTERM, which gives the service the time to stop its sessions, where
// kickstart -k may kill it; the job stays loaded, and KeepAlive starts its program again.
func (a *agents) Terminate(ctx context.Context, label string) error {
	code, err := a.run(ctx, "kill", "SIGTERM", a.target(label))
	if code == exitNoProcess {
		return nil
	}
	return err
}

func (a *agents) Kickstart(ctx context.Context, label string) error {
	_, err := a.run(ctx, "kickstart", a.target(label))
	return err
}

// Registration reads what launchctl print says of the job: the file it was loaded from, its
// path, is the definition for a LaunchAgent, and something else for a job an app registered
// through ServiceManagement, which also names the bundle of that app.
func (a *agents) Registration(ctx context.Context, label string) (install.Registration, error) {
	out, code, err := a.output(ctx, "print", a.target(label))
	if code == exitNotFound {
		return install.Registration{}, nil
	}
	if err != nil {
		return install.Registration{}, err
	}
	registration := install.Registration{Loaded: true}
	for line := range strings.Lines(string(out)) {
		// The properties of the job are indented once; those of its sections, more.
		line = strings.TrimRight(line, "\n")
		if path, ok := strings.CutPrefix(line, "\tpath = "); ok {
			registration.FromDefinition = path == a.Path(label)
		}
		if app, ok := strings.CutPrefix(line, "\tparent bundle identifier = "); ok {
			registration.App = app
		}
		if line == "\tstate = running" {
			registration.Running = true
		}
	}
	return registration, nil
}

// run runs launchctl with args, and returns its exit status and an error that says what it
// printed on its stderr.
func (a *agents) run(ctx context.Context, args ...string) (int, error) {
	_, code, err := a.output(ctx, args...)
	return code, err
}

// output runs launchctl with args, and returns what it printed on its stdout, its exit status, and
// an error that says what it printed on its stderr.
func (a *agents) output(ctx context.Context, args ...string) ([]byte, int, error) {
	out, err := a.sys.Output(ctx, a.launchctl, args...)
	if err == nil {
		return out, 0, nil
	}
	var exit *exec.ExitError
	if !errors.As(err, &exit) {
		return nil, -1, fmt.Errorf("launchctl %s: %w", args[0], err)
	}
	said := strings.Join(strings.Fields(string(exit.Stderr)), " ")
	return nil, exit.ExitCode(), fmt.Errorf("launchctl %s failed with status %d: %s", args[0], exit.ExitCode(), said)
}
