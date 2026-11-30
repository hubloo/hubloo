package sessionservice

import (
	"context"
	"sync"

	"github.com/hubloo/hubloo/internal/agenttools/builtin"
	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/store"
)

// updater changes the sessions on behalf of their agent. It journals like the SessionService but
// needs no executor: the executors need it, through the tools of the agent.
type updater struct {
	journal     journal
	completions *Completions
}

// NewSessionUpdater returns the SessionUpdater the tools of the agent change their session with.
func NewSessionUpdater(s store.Store, b bus.Bus, completions *Completions) builtin.SessionUpdater {
	return &updater{journal: journal{store: s, bus: b}, completions: completions}
}

func (u *updater) SetTitle(ctx context.Context, userID, sessionID, title string) error {
	return u.journal.run(ctx, userID, func(w *work) error {
		s, err := w.get(sessionID)
		if err != nil {
			return err
		}
		if s.GetTitle() == title {
			return nil
		}
		s.Title = title
		return w.update(s)
	})
}

// Complete records the summary of what the agent did; the session is done once the turn ends
// (see turnEnded), so that it never says so before the last words of the agent. The completion is
// recorded before the summary is written, so that the start of the turn, which the service may
// apply after this call, keeps the summary.
func (u *updater) Complete(ctx context.Context, userID, sessionID, summary string) error {
	u.completions.record(sessionID)
	err := u.journal.run(ctx, userID, func(w *work) error {
		s, err := w.get(sessionID)
		if err != nil {
			return err
		}
		if s.GetSummary() == summary {
			return nil
		}
		s.Summary = summary
		return w.update(s)
	})
	if err != nil {
		u.completions.take(sessionID)
	}
	return err
}

// Completions are the completions the agents gave in the turn under way, by session. The tools of
// an agent record one as they run, while the service applies the updates of the agent in their
// own time: the turn that ends takes it.
type Completions struct {
	mu       sync.Mutex
	sessions map[string]bool
}

// NewCompletions returns Completions without any.
func NewCompletions() *Completions {
	return &Completions{sessions: map[string]bool{}}
}

func (c *Completions) record(sessionID string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.sessions[sessionID] = true
}

// pending tells whether the agent of a session completed it in the turn under way.
func (c *Completions) pending(sessionID string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.sessions[sessionID]
}

// take forgets the completion of a session and tells whether there was one.
func (c *Completions) take(sessionID string) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	completed := c.sessions[sessionID]
	delete(c.sessions, sessionID)
	return completed
}
