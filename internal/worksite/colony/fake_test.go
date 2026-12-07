package colony_test

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/internal/worksite/colony"
	"github.com/hubloo/hubloo/internal/worksite/worksitetest"
	"github.com/hubloo/hubloo/internal/workspace"
	"github.com/hubloo/hubloo/internal/workspace/gitcli"
	"github.com/hubloo/hubloo/internal/workspace/workspacetest"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// timeout bounds what a test waits for.
const timeout = 10 * time.Second

// instructions are what the fake colony prints for colony agents.
const instructions = "Run the tests with colony test."

// fakeColony is a service of Colony in memory, whose environments are folders of a temporary root.
type fakeColony struct {
	root string

	mu      sync.Mutex
	version colony.Version
	// versionErr fails Version; versions counts its calls.
	versionErr error
	versions   int
	// hold, when set, runs in each call of Version before it answers, outside the lock of the fake.
	hold func(ctx context.Context)
	// repositories are the repositories added, by the URL of their origin.
	repositories map[string]string
	// noFile holds the repositories whose origin has no colony.yaml.
	noFile map[string]bool
	envs   map[string]colony.Environment
	// branches holds the branches of the origin, as repository/branch: an environment removed had
	// its branch pushed.
	branches map[string]bool
	// unpushed and uncommitted hold the environments holding work of either kind.
	unpushed, uncommitted map[string]bool
	// layout are the folders every worktree holds, as the default branch does.
	layout []string
	// closes counts the calls of Close.
	closes int
	// failNext fails the next call of the method it names with its error.
	failNext map[string]error
	created  []colony.NewEnvironment
	// started is when the service started, as the hello of its events tells.
	started time.Time
	// streams are the subscriptions to the events open now; subscriptions counts them all.
	streams       []*fakeStream
	subscriptions int
}

func newFakeColony(t *testing.T) *fakeColony {
	t.Helper()
	return &fakeColony{
		root: workspacetest.Dir(t), version: colony.Version{Version: "v0.1.0", APIs: []string{"v1"}, Environments: true},
		repositories: map[string]string{}, noFile: map[string]bool{}, envs: map[string]colony.Environment{},
		branches: map[string]bool{}, unpushed: map[string]bool{}, uncommitted: map[string]bool{},
		failNext: map[string]error{}, started: time.Date(2026, 12, 4, 8, 0, 0, 0, time.UTC),
	}
}

func (f *fakeColony) connect(string, []string) (colony.Service, error) { return f, nil }

// fail fails the next call of method with err; the caller holds f.mu.
func (f *fakeColony) fail(method string) error {
	err := f.failNext[method]
	delete(f.failNext, method)
	return err
}

func (f *fakeColony) Version(ctx context.Context) (colony.Version, error) {
	f.mu.Lock()
	f.versions++
	hold := f.hold
	f.mu.Unlock()
	if hold != nil {
		hold(ctx)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.version, f.versionErr
}

func (f *fakeColony) Close() {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.closes++
}

// closed returns how many times the provider let go of the fake.
func (f *fakeColony) closed() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.closes
}

func (f *fakeColony) AddRepository(_ context.Context, url string) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if err := f.fail("AddRepository"); err != nil {
		return "", err
	}
	normalized := workspace.NormalizeRemoteURL(url)
	if normalized == "" {
		return "", fmt.Errorf("the URL %q names no repository", url)
	}
	_, repository, _ := strings.Cut(normalized, "/")
	f.repositories[url] = repository
	return repository, nil
}

func (f *fakeColony) CreateEnvironment(_ context.Context, env colony.NewEnvironment) (colony.Environment, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.created = append(f.created, env)
	if err := f.fail("CreateEnvironment"); err != nil {
		return colony.Environment{}, err
	}
	switch {
	case !slices.Contains(mapsValues(f.repositories), env.Repository):
		return colony.Environment{}, fmt.Errorf("repository %s: %w", env.Repository, colony.ErrEnvironmentNotFound)
	case f.noFile[env.Repository]:
		return colony.Environment{}, fmt.Errorf("%s: %w", env.Repository, colony.ErrNoColonyFile)
	case f.envs[env.Name].Name != "":
		return colony.Environment{}, fmt.Errorf("the environment %s exists", env.Name)
	case env.Branch != "" && !f.branches[env.Repository+"/"+env.Branch]:
		return colony.Environment{}, fmt.Errorf("%s: %w", env.Branch, colony.ErrBranchNotFound)
	case env.From != "" && f.envs[env.From].Name == "":
		return colony.Environment{}, fmt.Errorf("%s: %w", env.From, colony.ErrEnvironmentNotFound)
	case env.Base != "" && !f.branches[env.Repository+"/"+env.Base]:
		return colony.Environment{}, fmt.Errorf("%s: %w", env.Base, colony.ErrBranchNotFound)
	}
	branch := env.Branch
	if branch == "" {
		branch = "colony/" + env.Name
	}
	path := filepath.Join(f.root, env.Repository, "envs", env.Name)
	for _, dir := range append([]string{"."}, f.layout...) {
		if err := os.MkdirAll(filepath.Join(path, dir), 0o750); err != nil {
			return colony.Environment{}, fmt.Errorf("make the worktree: %w", err)
		}
	}
	made := colony.Environment{Name: env.Name, Repository: env.Repository, Branch: branch, Path: path}
	f.envs[env.Name] = made
	return made, nil
}

func (f *fakeColony) Environment(_ context.Context, name string) (colony.Environment, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if err := f.fail("Environment"); err != nil {
		return colony.Environment{}, err
	}
	env, ok := f.envs[name]
	if !ok {
		return colony.Environment{}, fmt.Errorf("%s: %w", name, colony.ErrEnvironmentNotFound)
	}
	return env, nil
}

func (f *fakeColony) RemoveEnvironment(_ context.Context, name string, discard bool) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if err := f.fail("RemoveEnvironment"); err != nil {
		return err
	}
	env, ok := f.envs[name]
	switch {
	case !ok:
		return fmt.Errorf("%s: %w", name, colony.ErrEnvironmentNotFound)
	case f.uncommitted[name] && !discard:
		return fmt.Errorf("%s: %w", name, colony.ErrUncommittedWork)
	case f.unpushed[name] && !discard:
		return fmt.Errorf("%s: %w", name, colony.ErrUnpushedWork)
	}
	delete(f.envs, name)
	f.branches[env.Repository+"/"+env.Branch] = true
	if err := os.RemoveAll(env.Path); err != nil {
		return fmt.Errorf("remove the worktree: %w", err)
	}
	return nil
}

func (f *fakeColony) Events(ctx context.Context) (colony.EventStream, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if err := f.fail("Events"); err != nil {
		return nil, err
	}
	f.subscriptions++
	stream := &fakeStream{fake: f, ctx: ctx, started: f.started, items: make(chan streamItem, 64)}
	f.streams = append(f.streams, stream)
	return stream, nil
}

// streamItem is an event, or the error that ends a stream.
type streamItem struct {
	event colony.Event
	err   error
}

// fakeStream is a subscription to the events of the fake colony.
type fakeStream struct {
	fake    *fakeColony
	ctx     context.Context //nolint:containedctx // the context of the subscription, as the client keeps it
	started time.Time
	items   chan streamItem
}

func (s *fakeStream) Started() time.Time { return s.started }

func (s *fakeStream) Next() (colony.Event, error) {
	select {
	case item := <-s.items:
		return item.event, item.err
	case <-s.ctx.Done():
		return colony.Event{}, fmt.Errorf("the stream of the events: %w", s.ctx.Err())
	}
}

func (s *fakeStream) Close() error {
	s.fake.mu.Lock()
	defer s.fake.mu.Unlock()
	s.fake.streams = slices.DeleteFunc(s.fake.streams, func(open *fakeStream) bool { return open == s })
	return nil
}

// publish gives the events to every subscription open.
func (f *fakeColony) publish(events ...colony.Event) {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, stream := range f.streams {
		for _, e := range events {
			stream.items <- streamItem{event: e}
		}
	}
}

// end ends every subscription open with err, after the events published before.
func (f *fakeColony) end(err error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, stream := range f.streams {
		stream.items <- streamItem{err: err}
	}
	f.streams = nil
}

// listening waits until n subscriptions are open, and returns how many were made so far.
func (f *fakeColony) listening(t *testing.T, n int) int {
	t.Helper()
	var made int
	require.Eventually(t, func() bool {
		f.mu.Lock()
		defer f.mu.Unlock()
		made = f.subscriptions
		return len(f.streams) == n
	}, timeout, time.Millisecond, "%d subscriptions to the events", n)
	return made
}

// queue is the event of the whole queue, the runs named site/command.
func queue(running, waiting []worksitetest.QueuedRun) colony.Event {
	runs := func(queued []worksitetest.QueuedRun) []colony.Run {
		out := make([]colony.Run, 0, len(queued))
		for _, q := range queued {
			out = append(out, colony.Run{ID: q.Site + "/" + q.Command, Environment: q.Site, Command: q.Command})
		}
		return out
	}
	return colony.Event{Kind: colony.EventQueue, Running: runs(running), Waiting: runs(waiting)}
}

// set changes the fake under its lock.
func (f *fakeColony) set(change func(f *fakeColony)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	change(f)
}

func (f *fakeColony) calls() (versions int, created []colony.NewEnvironment) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.versions, slices.Clone(f.created)
}

func mapsValues(m map[string]string) []string {
	values := make([]string, 0, len(m))
	for _, v := range m {
		values = append(values, v)
	}
	return values
}

// environ is the environment of the agents in a test.
type environ []string

func (e environ) Environ(context.Context) []string { return e }

func (e environ) EnvironNow() []string { return e }

// fakeBin writes a colony executable into a new folder and returns the folder.
func fakeBin(t *testing.T) string {
	t.Helper()
	bin := workspacetest.Dir(t)
	writeColony(t, bin, "")
	return bin
}

// writeColony writes the colony executable of bin, extra making a new version of it.
func writeColony(t *testing.T, bin, extra string) {
	t.Helper()
	script := "#!/bin/sh\n# " + extra + "\nif [ \"$1\" = agents ]; then echo '" + instructions + "'; fi\n"
	require.NoError(t, os.WriteFile(filepath.Join(bin, "colony"), []byte(script), 0o700)) //nolint:gosec // an executable of the test
}

// agentsOnly is the system of the machine but for colony agents, answered without running the
// executable: a new executable takes macOS a second to clear on its first run.
type agentsOnly struct {
	system.System
}

func (agentsOnly) Output(_ context.Context, _ string, args ...string) ([]byte, error) {
	if slices.Equal(args, []string{"agents"}) {
		return []byte(instructions + "\n"), nil
	}
	return nil, fmt.Errorf("run %v: %w", args, errSomething)
}

// clock is a clock a test moves.
type clock struct {
	mu  sync.Mutex
	now time.Time
}

func (c *clock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

func (c *clock) advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.now = c.now.Add(d)
}

// setup is a provider on a fake colony found in the PATH of the agents, and its activity.
type setup struct {
	provider worksite.Provider
	colony   colony.Colony
	fake     *fakeColony
	bin      string
	clock    *clock
}

func newSetup(t *testing.T) setup {
	t.Helper()
	return newSetupLogged(t, zerolog.Nop())
}

// newSetupLogged is newSetup logging to log.
func newSetupLogged(t *testing.T, log zerolog.Logger) setup {
	t.Helper()
	fake := newFakeColony(t)
	bin := fakeBin(t)
	c := &clock{now: time.Date(2026, 12, 4, 9, 0, 0, 0, time.UTC)}
	col := colony.NewWithOptions(
		agentsOnly{system.New()}, environ{"PATH=" + bin}, gitcli.New(zerolog.Nop()), fake.connect,
		config.Config{HomeDir: workspacetest.Dir(t)}, log,
		colony.Options{Now: c.Now, EventsRetry: time.Millisecond, EventsMaxRetry: 4 * time.Millisecond},
	)
	t.Cleanup(col.Close)
	return setup{provider: col, colony: col, fake: fake, bin: bin, clock: c}
}

// repository makes a repository with a colony.yaml and an origin on a hosting server.
func repository(t *testing.T) *workspacetest.Repo {
	t.Helper()
	r := workspacetest.NewRepo(t)
	r.Commit(colony.File, "version: 1\n", "start")
	r.Git("remote", "add", "origin", "git@github.com:acme/shop.git")
	return r
}

// errSomething is a failure of the service of Colony with no meaning of its own.
var errSomething = errors.New("SOMETHING_FAILED")
