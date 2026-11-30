// Package session knows the agent sessions of the users: a generic conversation whose kind names
// the agent that runs it.
package session

import (
	"context"
	"errors"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

var (
	// ErrNotFound is returned when the session does not exist for the user.
	ErrNotFound = errors.New("SESSION_NOT_FOUND")
	// ErrExists is returned when another session of the user has the same identifier in the
	// executor.
	ErrExists = errors.New("SESSION_EXISTS")
	// ErrIDGiven is returned when a session to create already has an identifier: the repository
	// gives it one, so that a caller can never probe the identifiers of other users.
	ErrIDGiven = errors.New("SESSION_ID_GIVEN")
)

// SessionRepository stores the sessions. Every call is scoped to a user: a session of another
// user does not exist.
type SessionRepository interface {
	// Create stores a new session of the user and gives it an identifier, set in s; it refuses a
	// session that has one with ErrIDGiven. It fills what else s lacks: the creation time and the
	// update time (now), and empty settings.
	Create(ctx context.Context, userID string, s *hubloov1.Session) error
	// Get returns a session, or ErrNotFound.
	Get(ctx context.Context, userID, sessionID string) (*hubloov1.Session, error)
	// List returns the sessions of the user, the most recently updated first, the archived ones
	// only when asked.
	List(ctx context.Context, userID string, includeArchived bool) ([]*hubloov1.Session, error)
	// Update writes what may change in a session (its title, state, folder, settings, unread and
	// archived flags and pending permissions) and sets its update time to now, in s too. The
	// machine, the kind, the parent and the creation time never change.
	Update(ctx context.Context, userID string, s *hubloov1.Session) error
	// SetExecutorSessionID records the identifier the executor gave the session, to resume it; an
	// empty one forgets it.
	SetExecutorSessionID(ctx context.Context, userID, sessionID, executorSessionID string) error
	// ExecutorSessionID returns the identifier the executor gave the session, empty when it has
	// none yet.
	ExecutorSessionID(ctx context.Context, userID, sessionID string) (string, error)
	// GetByExecutorSessionID returns the session the executor knows by an identifier, or
	// ErrNotFound.
	GetByExecutorSessionID(ctx context.Context, userID, executorSessionID string) (*hubloov1.Session, error)
}
