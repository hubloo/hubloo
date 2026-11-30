// Package command remembers the commands of the users by the identifier the app gives each: a
// command the app sends again, after a timeout or a reconnection, applies once.
package command

import (
	"context"
	"time"
)

// CommandLog records the commands applied, per user and session. Every call is scoped to a user:
// the commands of another user are never seen.
type CommandLog interface {
	// Record records a command of the user on a session, an empty sessionID for a command that
	// creates its session, with what it produced. It reports true for a new command; for one
	// already recorded it changes nothing and returns false with the result recorded first. It
	// fails with user.ErrNotFound for an unknown user.
	Record(ctx context.Context, userID, sessionID, commandID, result string) (bool, string, error)
	// Forget removes a command, so that it can be given again once it has failed; forgetting an
	// unknown command changes nothing.
	Forget(ctx context.Context, userID, sessionID, commandID string) error
	// Prune forgets the commands of the user recorded before a time, which no app sends again any
	// more, and returns how many it forgot.
	Prune(ctx context.Context, userID string, before time.Time) (int64, error)
}
