// Package session knows the agent sessions of the users: a generic conversation whose kind names
// the agent that runs it.
package session

import (
	"context"
	"errors"
	"time"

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

const (
	// DefaultPageLimit is the size of a page of sessions when none is asked.
	DefaultPageLimit = 100
	// MaxPageLimit is the largest page of sessions.
	MaxPageLimit = 500
)

// Page asks for a page of sessions.
type Page struct {
	// IncludeArchived includes the archived sessions.
	IncludeArchived bool
	// Limit is the size of the page: DefaultPageLimit for 0, MaxPageLimit at most.
	Limit int
	// AfterUpdateTime and AfterID name the last session of the previous page, by its update time
	// and identifier: the page starts after it. A zero AfterID starts at the first session.
	AfterUpdateTime time.Time
	AfterID         string
}

// Version names a session as it stands: its identifier, when it last changed, and whether it is
// archived, which the fingerprint of the sessions not archived leaves out.
type Version struct {
	ID         string
	UpdateTime time.Time
	Archived   bool
}

// TaskSession is a session that is a chat of a task.
type TaskSession struct {
	// ID is the session.
	ID string
	// TaskID is the task.
	TaskID string
	// Role is what the session does for the task.
	Role hubloov1.TaskRole
}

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
	// ListPage returns a page of the sessions of the user in the order of List, and whether more
	// follow it.
	ListPage(ctx context.Context, userID string, page Page) ([]*hubloov1.Session, bool, error)
	// Versions returns the version of every session of the user, the archived ones included, in
	// the increasing order of their identifier compared byte by byte. It reads nothing else, for the
	// fingerprint of the state the app checks now and then.
	Versions(ctx context.Context, userID string) ([]Version, error)
	// OfTasks returns the sessions of the user that are chats of the tasks taskIDs, the archived ones
	// included, the latest created first.
	OfTasks(ctx context.Context, userID string, taskIDs []string) ([]TaskSession, error)
	// Update writes what may change in a session (its title, state, folder, settings, archived
	// flag, pending permissions, summary, failure, pending effort, and its task with what it does for
	// it) and sets its update time to now, in s too. The machine, the kind, the parent, the creation
	// time and whether it was imported never change, and the unread flag is derived from the read
	// cursor of the user.
	Update(ctx context.Context, userID string, s *hubloov1.Session) error
	// UpdateAt is Update with the update time set to at rather than now: an imported session
	// changes when its conversation did, not when the import ran.
	UpdateAt(ctx context.Context, userID string, s *hubloov1.Session, at time.Time) error
	// Delete deletes a session and its sub-agents, with their items, touched paths, read cursors
	// and import states, remembers the identifiers their executor knows them by
	// (ConversationDeleted), and returns the identifiers of the sessions deleted; it fails with
	// ErrNotFound when the session is not the user's. Every call sees them deleted at once, the
	// events of the user that name them included (event.EventLog.After); the storage may remove
	// their items and touched paths, and rewrite those events, in the background.
	Delete(ctx context.Context, userID, sessionID string) ([]string, error)
	// ConversationDeleted tells whether the user deleted the session the executor knows by
	// executorSessionID, or a session gave that conversation up for another: the import of the
	// history leaves it alone.
	ConversationDeleted(ctx context.Context, userID, executorSessionID string) (bool, error)
	// SetExecutorSessionID records the identifier of the session of an agent that started, to
	// resume it; an empty one forgets it. One that replaces another gives up the conversation of
	// the one replaced, which ConversationDeleted then tells. It fails with ErrExists when another
	// session of the user has it.
	SetExecutorSessionID(ctx context.Context, userID, sessionID, executorSessionID string) error
	// ClaimExecutorSessionID records the identifier the service gives the agent of the session for
	// its first start, before it runs: the session is known by it at once, yet its agent starts a new
	// session rather than resume one. It fails with ErrExists when another session of the user has
	// it.
	ClaimExecutorSessionID(ctx context.Context, userID, sessionID, executorSessionID string) error
	// ExecutorSessionID returns the identifier of the session of the agent, empty when it has none
	// yet, and whether the agent started it, to resume it, or only had it claimed for its first
	// start.
	ExecutorSessionID(ctx context.Context, userID, sessionID string) (string, bool, error)
	// GetByExecutorSessionID returns the session the executor knows by an identifier, or
	// ErrNotFound.
	GetByExecutorSessionID(ctx context.Context, userID, executorSessionID string) (*hubloov1.Session, error)
	// ConversationHeldByOthers tells whether a session of a user other than userID holds the
	// conversation the executor knows by executorSessionID, claimed or started, or held it until
	// it was deleted or gave it up. It is the one call made for a user that reads across users: the
	// executor keeps one history for every user of the machine, and the import of one user must
	// leave alone the conversation of another, which would otherwise show up in their sessions and
	// their search. It answers whether, never whose.
	ConversationHeldByOthers(ctx context.Context, userID, executorSessionID string) (bool, error)
}

// ReadCursorRepository keeps, for each user and session, where the user read the session up to and
// where its agent last wrote something the user has to see, both as sequences of the events of the
// user. A session is unread when its agent wrote after the last read; each session the
// SessionRepository returns says so. Every call is scoped to a user, and fails with ErrNotFound
// when the session is not the user's.
type ReadCursorRepository interface {
	// Wrote records that the agent of the session wrote something the user has to see, announced
	// by the event seq. An older seq than the one recorded changes nothing.
	Wrote(ctx context.Context, userID, sessionID string, seq int64) error
	// Read records that the user has seen the session up to the event seq. An older seq than the
	// one recorded changes nothing.
	Read(ctx context.Context, userID, sessionID string, seq int64) error
}
