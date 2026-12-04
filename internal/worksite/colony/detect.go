package colony

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/userenv"
	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// APIVersion is the version of the API of Colony this provider speaks.
const APIVersion = "v1"

// DefaultRetryAfter is how long a colony found unusable is not looked at again, unless its
// executable changes: each look may start its service, which takes seconds.
const DefaultRetryAfter = time.Minute

// The codes of the statuses of a colony that is not used.
const (
	// CodeNotFound: no colony executable.
	CodeNotFound = "COLONY_NOT_FOUND"
	// CodeIncompatible: its service serves no API this provider speaks.
	CodeIncompatible = "COLONY_INCOMPATIBLE"
	// CodeUnreachable: its service does not answer and cannot be started.
	CodeUnreachable = "COLONY_UNREACHABLE"
	// CodeNoEnvironments: it gives no environments yet.
	CodeNoEnvironments = "COLONY_NO_ENVIRONMENTS"
)

// executable is the name of the program of Colony.
const executable = "colony"

// detector finds the colony of the machine and tells whether its service can be used, again each
// time its executable may have appeared or changed.
type detector struct {
	sys        system.System
	env        userenv.Environment
	connect    Connect
	home       string
	log        zerolog.Logger
	now        func() time.Time
	retryAfter time.Duration

	// looking serialises the looks, so that sessions created together start the service once.
	looking sync.Mutex
	// mu guards last.
	mu sync.Mutex
	// last is the last look at a colony found; nil before the first, or once a call failed in a
	// way that calls for a new look.
	last *detection
}

// detection is what a look at a colony found.
type detection struct {
	path  string
	stamp system.Stamp
	at    time.Time
	// status is whether the colony can be used.
	status worksite.Status
	// service reaches it, nil unless it can be used.
	service Service
	// instructions are what colony agents prints, for the agents working in its environments.
	instructions string
}

func newDetector(
	sys system.System, env userenv.Environment, connect Connect, home string, log zerolog.Logger, opts Options,
) *detector {
	if opts.Now == nil {
		opts.Now = time.Now
	}
	if opts.RetryAfter <= 0 {
		opts.RetryAfter = DefaultRetryAfter
	}
	return &detector{
		sys: sys, env: env, connect: connect, home: home, log: log, now: opts.Now, retryAfter: opts.RetryAfter,
	}
}

// detect returns what the colony of the machine is now: the last look while its executable is the
// same and the look found it usable, or is recent; a new look otherwise.
func (d *detector) detect(ctx context.Context) *detection {
	d.looking.Lock()
	defer d.looking.Unlock()
	path, found := d.find(ctx)
	if !found {
		return &detection{status: worksite.Status{
			Provider: Name, Code: CodeNotFound,
			Reason: "colony is neither in the PATH nor where go install puts it (go install github.com/hubloo/colony@latest)",
		}}
	}
	stamp, err := d.sys.Stat(path)
	if err != nil {
		return &detection{status: worksite.Status{
			Provider: Name, Path: path, Code: CodeNotFound, Reason: fmt.Sprintf("colony cannot be read: %v", err),
		}}
	}
	d.mu.Lock()
	last := d.last
	d.mu.Unlock()
	if last != nil && last.path == path && last.stamp == stamp &&
		(last.status.Available || d.now().Sub(last.at) < d.retryAfter) {
		return last
	}
	looked := d.look(ctx, path, stamp)
	if ctx.Err() == nil {
		// A look the caller gave up on says nothing of the colony.
		d.mu.Lock()
		replaced := d.last
		d.last = looked
		d.mu.Unlock()
		closeService(replaced)
	}
	return looked
}

// look reads the version of the colony at path, starting its service when nothing answers, and
// what it tells the agents.
func (d *detector) look(ctx context.Context, path string, stamp system.Stamp) *detection {
	looked := &detection{path: path, stamp: stamp, at: d.now(), status: worksite.Status{Provider: Name, Path: path}}
	service, err := d.connect(path, d.env.Environ(ctx))
	if err != nil {
		looked.status.Code, looked.status.Reason = CodeUnreachable, fmt.Sprintf("colony cannot be reached: %v", err)
		return looked
	}
	version, err := service.Version(ctx)
	looked.status.Version = version.Version
	if err != nil || !slices.Contains(version.APIs, APIVersion) || !version.Environments {
		// An unusable colony is looked at again with a new client.
		defer service.Close()
	}
	switch {
	case errors.Is(err, ErrIncompatibleAPI) || err == nil && !slices.Contains(version.APIs, APIVersion):
		looked.status.Code = CodeIncompatible
		looked.status.Reason = fmt.Sprintf("colony %s serves the API %s, and hubloo speaks %s: update the older of the two",
			describe(version.Version), describeAPIs(version.APIs), APIVersion)
		return looked
	case err != nil:
		looked.status.Code, looked.status.Reason = CodeUnreachable, fmt.Sprintf("the service of colony does not answer: %v", err)
		return looked
	case !version.Environments:
		looked.status.Code = CodeNoEnvironments
		looked.status.Reason = fmt.Sprintf("colony %s gives no environments yet: update it", describe(version.Version))
		return looked
	}
	out, err := d.sys.Output(ctx, path, "agents")
	if err != nil {
		// The guard still tells the agent what to run instead of each command it refuses.
		d.log.Warn().Err(err).Msg("read what colony tells the agents")
	}
	looked.instructions = strings.TrimSpace(string(out))
	looked.status.Available, looked.service = true, service
	return looked
}

// failed forgets the last look when err says the service went away or changed, so that the next
// call looks again, and returns err.
func (d *detector) failed(err error) error {
	if errors.Is(err, ErrUnreachable) || errors.Is(err, ErrIncompatibleAPI) {
		d.mu.Lock()
		forgotten := d.last
		d.last = nil
		d.mu.Unlock()
		closeService(forgotten)
	}
	return err
}

// closeService lets go of the connections of the service of a look no longer used.
func closeService(looked *detection) {
	if looked != nil && looked.service != nil {
		looked.service.Close()
	}
}

// find returns the first colony of the PATH of the agents, then of where go install puts it, its
// links resolved: the PATH of the service, which launchd gives, holds only the folders of the
// system.
func (d *detector) find(ctx context.Context) (string, bool) {
	var dirs []string
	gobin, gopath := "", ""
	for _, entry := range d.env.Environ(ctx) {
		key, value, _ := strings.Cut(entry, "=")
		switch key {
		case "PATH":
			dirs = append(dirs, filepath.SplitList(value)...)
		case "GOBIN":
			gobin = value
		case "GOPATH":
			gopath = value
		}
	}
	dirs = append(dirs, gobin)
	for _, dir := range filepath.SplitList(gopath) {
		dirs = append(dirs, filepath.Join(dir, "bin"))
	}
	if d.home != "" {
		dirs = append(dirs, filepath.Join(d.home, "go", "bin"))
	}
	for _, dir := range dirs {
		if !filepath.IsAbs(dir) {
			continue
		}
		resolved, err := d.sys.EvalSymlinks(filepath.Join(dir, executable))
		if err == nil && d.sys.IsExecutable(resolved) {
			return resolved, true
		}
	}
	return "", false
}

func describe(version string) string {
	if version == "" {
		return "of an unknown version"
	}
	return version
}

func describeAPIs(apis []string) string {
	if len(apis) == 0 {
		return "of no version"
	}
	return strings.Join(apis, ", ")
}
