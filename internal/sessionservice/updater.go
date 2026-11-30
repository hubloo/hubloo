package sessionservice

import (
	"context"

	"github.com/hubloo/hubloo/internal/agenttools/builtin"
	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/store"
)

// updater changes the sessions on behalf of their agent. It journals like the SessionService but
// needs no executor: the executors need it, through the tools of the agent.
type updater struct {
	journal journal
}

// NewSessionUpdater returns the SessionUpdater the tools of the agent change their session with.
func NewSessionUpdater(s store.Store, b bus.Bus) builtin.SessionUpdater {
	return &updater{journal: journal{store: s, bus: b}}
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
// (see turnEnded), so that it never says so before the last words of the agent.
func (u *updater) Complete(ctx context.Context, userID, sessionID, summary string) error {
	return u.journal.run(ctx, userID, func(w *work) error {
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
}
