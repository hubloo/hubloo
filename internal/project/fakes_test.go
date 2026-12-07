package project_test

import (
	"context"
	"errors"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/workspace"
)

// fakeRepo answers the git states and commits the test sets.
type fakeRepo struct {
	// gate, when set, holds each read of a state until the test sends on it the outcome of that
	// read: the test knows a read has started, and so that the one before it has ended.
	gate chan read

	mu sync.Mutex
	// gated is the failure of the commits the last gated read was given.
	gated      error
	states     map[string]workspace.State
	stateErr   error
	commits    []workspace.Commit
	commitsErr map[string]error
	bases      []string
}

func newFakeRepo() *fakeRepo {
	return &fakeRepo{states: map[string]workspace.State{}, commitsErr: map[string]error{}}
}

func (r *fakeRepo) set(dir string, st workspace.State) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.states[dir] = st
}

// updateAPI changes the state of the folder api.
func (r *fakeRepo) updateAPI(change func(*workspace.State)) {
	r.mu.Lock()
	defer r.mu.Unlock()
	st := r.states[api]
	change(&st)
	r.states[api] = st
}

func (r *fakeRepo) setCommits(commits []workspace.Commit) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.commits = commits
}

func (r *fakeRepo) failState(err error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.stateErr = err
}

func (r *fakeRepo) failCommits(base string, err error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.commitsErr[base] = err
}

func (r *fakeRepo) basesAsked() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]string(nil), r.bases...)
}

func (r *fakeRepo) State(ctx context.Context, dir string) (workspace.State, error) {
	if r.gate != nil {
		select {
		case outcome := <-r.gate:
			if outcome.stateErr != nil {
				return workspace.State{}, outcome.stateErr
			}
			r.mu.Lock()
			r.gated = outcome.commitsErr
			r.mu.Unlock()
		case <-ctx.Done():
			return workspace.State{}, ctx.Err()
		}
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.stateErr != nil {
		return workspace.State{}, r.stateErr
	}
	return r.states[dir], nil
}

// Locate answers the state set for dir: the tracker never asks for it.
func (r *fakeRepo) Locate(_ context.Context, dir string) (workspace.State, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.states[dir], nil
}

// Origin is never asked by the tracker.
func (r *fakeRepo) Origin(context.Context, string) (string, error) {
	return "", nil
}

// Changes is never asked by the tracker.
func (r *fakeRepo) Changes(context.Context, string, ...string) (workspace.ChangedFiles, error) {
	return workspace.ChangedFiles{}, nil
}

func (r *fakeRepo) Commits(_ context.Context, _, base string, limit int) ([]workspace.Commit, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.bases = append(r.bases, base)
	if err := r.gated; err != nil {
		r.gated = nil
		return nil, err
	}
	if err := r.commitsErr[base]; err != nil {
		return nil, err
	}
	return r.commits[:min(len(r.commits), limit)], nil
}

// fakeWatcher counts the watches of each folder and delivers the changes the test sends.
type fakeWatcher struct {
	mu       sync.Mutex
	watched  map[string]int
	watchErr error
	changes  chan workspace.Change
}

func newFakeWatcher() *fakeWatcher {
	return &fakeWatcher{watched: map[string]int{}, changes: make(chan workspace.Change)}
}

func (w *fakeWatcher) Watch(_ context.Context, dir string) (workspace.State, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if errors.Is(w.watchErr, workspace.ErrWatcherClosed) {
		return workspace.State{}, w.watchErr
	}
	// Any other failure follows the folder all the same.
	w.watched[filepath.Clean(dir)]++
	return workspace.State{}, w.watchErr
}

func (w *fakeWatcher) Unwatch(dir string) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.watched[dir]--
	if w.watched[dir] == 0 {
		delete(w.watched, dir)
	}
}

func (w *fakeWatcher) Poke(string) {}

func (w *fakeWatcher) Changes() <-chan workspace.Change { return w.changes }

func (w *fakeWatcher) Close() error {
	close(w.changes)
	return nil
}

func (w *fakeWatcher) watches() map[string]int {
	w.mu.Lock()
	defer w.mu.Unlock()
	out := map[string]int{}
	for dir, n := range w.watched {
		out[dir] = n
	}
	return out
}

// fakeClock makes tickers the test ticks by hand.
type fakeClock struct {
	mu      sync.Mutex
	tickers []*fakeTicker
}

type fakeTicker struct {
	c       chan time.Time
	stopped chan struct{}
	once    sync.Once
}

func (c *fakeClock) NewTicker(time.Duration) project.Ticker {
	c.mu.Lock()
	defer c.mu.Unlock()
	t := &fakeTicker{c: make(chan time.Time, 1), stopped: make(chan struct{})}
	c.tickers = append(c.tickers, t)
	return t
}

// tick ticks the newest ticker, made by the last session tracked.
func (c *fakeClock) tick(t *testing.T) {
	t.Helper()
	c.mu.Lock()
	require.NotEmpty(t, c.tickers)
	ticker := c.tickers[len(c.tickers)-1]
	c.mu.Unlock()
	ticker.c <- time.Now()
}

func (c *fakeClock) allStopped(t *testing.T) {
	t.Helper()
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, ticker := range c.tickers {
		select {
		case <-ticker.stopped:
		default:
			t.Fatal("a ticker still runs")
		}
	}
}

func (t *fakeTicker) C() <-chan time.Time { return t.c }

func (t *fakeTicker) Stop() { t.once.Do(func() { close(t.stopped) }) }

var errBoom = errors.New("boom")

// read is the outcome of a gated read: its state, or its commits, fail with their error when set.
type read struct {
	stateErr   error
	commitsErr error
}
