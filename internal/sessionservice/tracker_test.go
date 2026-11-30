package sessionservice_test

import (
	"context"
	"slices"
	"sync"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/project"
)

// fakeTracker records what the service asks of it and sends the updates the test gives it.
type fakeTracker struct {
	mu        sync.Mutex
	tracked   map[string]string
	untracked []string
	pokes     []string
	observed  []string
	states    map[string]*hubloov1.GitState
	listeners []func(project.Update)
	trackErr  error
}

func newFakeTracker() *fakeTracker {
	return &fakeTracker{tracked: map[string]string{}, states: map[string]*hubloov1.GitState{}}
}

func (f *fakeTracker) Track(_ context.Context, _, sessionID, folder string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.tracked[sessionID] = folder
	return f.trackErr
}

func (f *fakeTracker) Untrack(_, sessionID string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.untracked = append(f.untracked, sessionID)
}

func (f *fakeTracker) Poke(_, sessionID string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.pokes = append(f.pokes, sessionID)
}

func (f *fakeTracker) Observe(_, _, command string) project.Reaction {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.observed = append(f.observed, command)
	return project.Classify(command)
}

func (f *fakeTracker) State(_, sessionID string) (*hubloov1.GitState, bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	git, ok := f.states[sessionID]
	return git, ok
}

func (f *fakeTracker) Subscribe(fn func(project.Update)) func() {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.listeners = append(f.listeners, fn)
	index := len(f.listeners) - 1
	return func() {
		f.mu.Lock()
		defer f.mu.Unlock()
		f.listeners[index] = nil
	}
}

func (f *fakeTracker) Close() error { return nil }

// send gives an update to the subscribers, and keeps its state.
func (f *fakeTracker) send(u project.Update) {
	f.mu.Lock()
	f.states[u.SessionID] = u.Git
	listeners := slices.Clone(f.listeners)
	f.mu.Unlock()
	for _, fn := range listeners {
		if fn != nil {
			fn(u)
		}
	}
}

func (f *fakeTracker) folder(sessionID string) string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.tracked[sessionID]
}

func (f *fakeTracker) seen() (pokes, observed, untracked []string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.pokes...), append([]string(nil), f.observed...), append([]string(nil), f.untracked...)
}
