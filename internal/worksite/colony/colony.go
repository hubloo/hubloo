// Package colony is the provider of the environments of Colony (github.com/hubloo/colony): a new
// session whose folder is a git repository with a colony.yaml at its root works in an environment
// of its own, a worktree Colony prepares from the origin of the repository, when the colony of the
// machine is found and speaks the API of this provider (docs/colony.md).
package colony

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/tool"
	"github.com/hubloo/hubloo/internal/userenv"
	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/internal/workspace"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// Name is the name of the provider on the sites it gives, and of Colony among the tools.
const Name = "colony"

// Title is the name of Colony as people read it.
const Title = "Colony"

// File is the file at the root of a repository that tells Colony what its work needs: a folder
// without it is not served.
const File = "colony.yaml"

// ErrNoOrigin is returned for a repository with a colony.yaml but without origin: Colony clones
// from the origin, never from the folder of the user.
var ErrNoOrigin = errors.New("NO_ORIGIN")

// maxName bounds the name of an environment: Colony makes folders and branches of it.
const maxName = 63

// Options tune the provider and its activity; a zero field takes its default.
type Options struct {
	// Now is the clock; time.Now by default.
	Now func() time.Time
	// RetryAfter is how long a colony found unusable is not looked at again, unless its
	// executable changes; DefaultRetryAfter by default.
	RetryAfter time.Duration
	// EventsRetry is how long the activity waits before it subscribes again to the events of a
	// colony that ended them, doubled after each subscription that failed up to EventsMaxRetry;
	// DefaultEventsRetry and DefaultEventsMaxRetry by default.
	EventsRetry, EventsMaxRetry time.Duration
}

// Colony is the colony of the machine: the provider of its environments, their activity, what the
// queue of the machine runs and holds for each of them, and a tool of the machine. Fx gives the one
// value as the three, so that they share one detection of Colony.
type Colony interface {
	worksite.Provider
	worksite.Activity
	tool.Tool
	// Close stops following the events of the service of Colony, and waits for the goroutine that
	// follows them.
	Close()
}

type provider struct {
	*detector
	git      workspace.GitRepository
	log      zerolog.Logger
	activity *activity
}

// New returns the provider of the environments of the colony found in the PATH of env, or where go
// install puts it, reached through connect, and their activity: git reads the folders the users
// choose. The activity follows the events of the service of Colony while a site is watched, until
// Close.
func New(
	sys system.System, env userenv.Environment, git workspace.GitRepository, connect Connect, cfg config.Config,
	log zerolog.Logger,
) Colony {
	return NewWithOptions(sys, env, git, connect, cfg, log, Options{})
}

// NewWithOptions is New tuned by opts.
func NewWithOptions(
	sys system.System, env userenv.Environment, git workspace.GitRepository, connect Connect, cfg config.Config,
	log zerolog.Logger, opts Options,
) Colony {
	log = log.With().Str("component", "colony").Logger()
	d := newDetector(sys, env, connect, cfg.HomeDir, log, opts)
	return &provider{detector: d, git: git, log: log, activity: newActivity(d, log, opts)}
}

// Name names the provider on the sites it gives, and the activity of those sites.
func (p *provider) Name() string { return Name }

// Status tells whether colony is installed on the machine, and whether it gives environments now.
func (p *provider) Status(ctx context.Context) tool.Status {
	return p.detect(ctx).status
}

// Open gives a new session an environment of its own, from the default branch of the origin of the
// repository of its folder.
func (p *provider) Open(ctx context.Context, req worksite.Request) (worksite.Site, error) {
	c, err := p.check(ctx, req.Folder)
	if err != nil {
		return worksite.Site{}, err
	}
	if c.origin == "" {
		return worksite.Site{}, fmt.Errorf("the repository has no origin for colony to clone from: %w", ErrNoOrigin)
	}
	repository, err := c.colony.service.AddRepository(ctx, c.origin)
	if err != nil {
		return worksite.Site{}, p.failed(fmt.Errorf("add the repository to colony: %w", err))
	}
	name := environmentName(req.Name)
	env, err := c.colony.service.CreateEnvironment(ctx, NewEnvironment{Name: name, Repository: repository})
	if err != nil {
		return worksite.Site{}, p.failed(fmt.Errorf("create the environment %s: %w", name, err))
	}
	return site(env, relative(c.repo.Root, req.Folder), c.colony.instructions, false), nil
}

// Offer tells that a session in folder would get an environment, from the default branch of the
// origin, after the checks Open runs before it asks Colony for anything: it asks for nothing.
func (p *provider) Offer(ctx context.Context, folder string) (worksite.Offer, error) {
	c, err := p.check(ctx, folder)
	if err != nil {
		return worksite.Offer{}, err
	}
	if c.origin == "" {
		return worksite.Offer{}, fmt.Errorf("%w: %w", worksite.ErrNotServed, ErrNoOrigin)
	}
	return worksite.Offer{Provider: Name, Title: Title, Base: c.repo.DefaultBranch}, nil
}

// checked is what the checks of a folder learnt: where it lies in git, the colony that would serve
// it, and the URL of origin of its repository, empty without origin. The URL may carry
// credentials: it is never logged, stored nor shown.
type checked struct {
	repo   workspace.State
	colony *detection
	origin string
}

// check runs the checks of a folder Open and Offer share: it is in a git repository with a
// colony.yaml at its root, and Colony is usable; ErrNotServed otherwise.
func (p *provider) check(ctx context.Context, folder string) (checked, error) {
	st, err := p.git.Locate(ctx, folder)
	if err != nil {
		return checked{}, fmt.Errorf("%w: read the repository of the folder: %w", worksite.ErrNotServed, err)
	}
	if !st.IsRepo || !hasFile(st.Root) {
		return checked{}, worksite.ErrNotServed
	}
	// Without a usable Colony, the folder is not served whatever it holds: the session works in it
	// as it always did, and nothing is said.
	d := p.detect(ctx)
	if !d.status.Usable() {
		return checked{}, fmt.Errorf("%w: %s", worksite.ErrNotServed, d.status.Reason)
	}
	origin, err := p.git.Origin(ctx, st.Root)
	if err != nil {
		return checked{}, fmt.Errorf("read the origin of the repository: %w", err)
	}
	return checked{repo: st, colony: d, origin: origin}, nil
}

// Reopen gives a session its environment again: the same while it is there, else made again on its
// branch, else made anew from the default branch.
func (p *provider) Reopen(ctx context.Context, previous worksite.Site, req worksite.Request) (worksite.Site, error) {
	d := p.detect(ctx)
	if !d.status.Usable() {
		return worksite.Site{}, fmt.Errorf("%w: %s", worksite.ErrNotServed, d.status.Reason)
	}
	sub := p.subfolder(ctx, req.Folder)
	env, err := d.service.Environment(ctx, previous.Name)
	if err == nil {
		return site(env, sub, d.instructions, false), nil
	}
	if !errors.Is(err, ErrEnvironmentNotFound) {
		return worksite.Site{}, p.failed(fmt.Errorf("find the environment %s: %w", previous.Name, err))
	}
	wanted := NewEnvironment{Name: previous.Name, Repository: previous.Repository, Branch: previous.Branch}
	env, err = d.service.CreateEnvironment(ctx, wanted)
	renewed := previous.Branch != "" && errors.Is(err, ErrBranchNotFound)
	if renewed {
		// The branch went with the environment, as when it was merged and deleted: the session goes
		// on from the default branch, where its work landed if it was ever pushed.
		wanted.Branch = ""
		env, err = d.service.CreateEnvironment(ctx, wanted)
	}
	if err != nil {
		return worksite.Site{}, p.failed(fmt.Errorf("make the environment %s again: %w", previous.Name, err))
	}
	return site(env, sub, d.instructions, renewed), nil
}

// Branch gives a duplicate or a fork an environment of its own from the branch of source as the
// origin has it, else from the default branch: Colony starts a new branch from a branch of the
// origin only.
func (p *provider) Branch(ctx context.Context, source worksite.Site, req worksite.Request) (worksite.Site, error) {
	d := p.detect(ctx)
	if !d.status.Usable() {
		return worksite.Site{}, fmt.Errorf("%w: %s", worksite.ErrNotServed, d.status.Reason)
	}
	name := environmentName(req.Name)
	wanted := NewEnvironment{Name: name, Repository: source.Repository, From: source.Name}
	env, err := d.service.CreateEnvironment(ctx, wanted)
	if err == nil {
		copied := site(env, p.subfolder(ctx, req.Folder), d.instructions, false)
		copied.FromSource = true
		return copied, nil
	}
	if errors.Is(err, ErrEnvironmentNotFound) {
		// The source let its environment go: the copy starts from its branch as the origin has it.
		wanted.From, wanted.Base = "", source.Branch
		env, err = d.service.CreateEnvironment(ctx, wanted)
	}
	if source.Branch != "" && errors.Is(err, ErrBranchNotFound) {
		// The origin lacks the branch of the source, never pushed: the copy starts from the default
		// branch.
		wanted.Base = ""
		env, err = d.service.CreateEnvironment(ctx, wanted)
	}
	if err != nil {
		return worksite.Site{}, p.failed(fmt.Errorf("create the environment %s: %w", name, err))
	}
	return site(env, p.subfolder(ctx, req.Folder), d.instructions, false), nil
}

// Release removes the environment of a session, unless it holds work not pushed or not committed
// and discard is false.
func (p *provider) Release(ctx context.Context, held worksite.Site, discard bool) (worksite.Site, error) {
	d := p.detect(ctx)
	if !d.status.Usable() {
		return held, fmt.Errorf("%w: %s", worksite.ErrNotServed, d.status.Reason)
	}
	env, err := d.service.Environment(ctx, held.Name)
	if errors.Is(err, ErrEnvironmentNotFound) {
		return held, nil
	}
	if err != nil {
		return held, p.failed(fmt.Errorf("find the environment %s: %w", held.Name, err))
	}
	// The branch is the one the agent left the worktree on, which a later Reopen takes again.
	held.Branch = env.Branch
	err = d.service.RemoveEnvironment(ctx, held.Name, discard)
	switch {
	case err == nil, errors.Is(err, ErrEnvironmentNotFound):
		return held, nil
	case errors.Is(err, ErrUnpushedWork):
		return held, fmt.Errorf("remove the environment %s: %w", held.Name, worksite.ErrUnpushedWork)
	case errors.Is(err, ErrUncommittedWork):
		return held, fmt.Errorf("remove the environment %s: %w", held.Name, worksite.ErrUncommittedWork)
	}
	return held, p.failed(fmt.Errorf("remove the environment %s: %w", held.Name, err))
}

// subfolder returns where folder lies in its repository, empty at its root or when it cannot be
// told, as when the folder is gone.
func (p *provider) subfolder(ctx context.Context, folder string) string {
	st, err := p.git.Locate(ctx, folder)
	if err != nil || !st.IsRepo {
		return ""
	}
	return relative(st.Root, folder)
}

// site is the site of an environment, the agent working in sub, the same folder of the repository
// as the one its user chose, when the worktree has it.
func site(env Environment, sub, instructions string, renewed bool) worksite.Site {
	dir := env.Path
	if sub != "" {
		if info, err := os.Stat(filepath.Join(env.Path, sub)); err == nil && info.IsDir() {
			dir = filepath.Join(env.Path, sub)
		}
	}
	return worksite.Site{
		Provider: Name, Name: env.Name, Repository: env.Repository, Dir: dir, Branch: env.Branch,
		Instructions: instructions, Renewed: renewed,
	}
}

// relative returns folder relative to root, empty when it is root or outside it.
func relative(root, folder string) string {
	rel, err := filepath.Rel(root, folder)
	if err != nil || rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return ""
	}
	return rel
}

// hasFile tells whether the root of a repository holds a colony.yaml.
func hasFile(root string) bool {
	info, err := os.Stat(filepath.Join(root, File))
	return err == nil && info.Mode().IsRegular()
}

// environmentName makes the name of an environment from the name of a site: lowercase letters,
// digits and dashes, which every file system and git take in a folder and a branch.
func environmentName(name string) string {
	var b strings.Builder
	dash := false
	for _, r := range strings.ToLower(name) {
		if r >= 'a' && r <= 'z' || r >= '0' && r <= '9' {
			b.WriteRune(r)
			dash = false
			continue
		}
		if !dash && b.Len() > 0 {
			b.WriteByte('-')
			dash = true
		}
	}
	out := strings.TrimRight(b.String(), "-")
	if len(out) > maxName {
		out = strings.TrimRight(out[:maxName], "-")
	}
	return out
}
