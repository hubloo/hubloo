// Package event knows what happens to the sessions of the users: the durable events, journaled in
// the order they happened, which the clients replay from where they stopped.
package event

import (
	"context"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// DefaultLimit is the number of events After returns when no limit is asked.
const DefaultLimit = 500

// EventLog journals the durable events. Every call is scoped to a user, whose events are numbered
// 1, 2, 3… without a gap, so a client that sees a gap knows it missed one.
type EventLog interface {
	// Append journals an event of the user and returns the sequence it got, the one after the
	// last event of the user, also set in e; an event without a time gets now.
	Append(ctx context.Context, userID string, e *hubloov1.Event) (int64, error)
	// After returns, in order, the events of the user after a sequence, at most limit
	// (DefaultLimit for 0). Every event of a session deleted (session.SessionRepository.Delete)
	// reads as Deleted(sessionID), with its sequence and time, from the commit of the deletion on:
	// the journal shows nothing of a deleted session, and its numbering stays without a gap.
	After(ctx context.Context, userID string, after int64, limit int) ([]*hubloov1.Event, error)
	// Erase replaces every event of a session of the user with Deleted(sessionID), keeping its
	// sequence and time: the journal keeps nothing of a deleted session, and its numbering stays
	// without a gap.
	Erase(ctx context.Context, userID, sessionID string) error
	// Cursor returns the sequence of the last event of the user, 0 when there is none.
	Cursor(ctx context.Context, userID string) (int64, error)
}

// Deleted returns the event that tells the clients to forget a deleted session.
func Deleted(sessionID string) *hubloov1.Event {
	return &hubloov1.Event{Change: &hubloov1.Event_Session{Session: &hubloov1.Session{Id: sessionID, Deleted: true}}}
}

// SessionID returns the session an event is about.
func SessionID(e *hubloov1.Event) string {
	switch change := e.GetChange().(type) {
	case *hubloov1.Event_Session:
		return change.Session.GetId()
	case *hubloov1.Event_Item:
		return change.Item.GetSessionId()
	case *hubloov1.Event_Git:
		return change.Git.GetSessionId()
	case *hubloov1.Event_Module:
		return change.Module.GetSessionId()
	default:
		return ""
	}
}
