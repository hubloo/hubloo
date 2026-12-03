// Package importer imports the history of this machine for its default user, the user of the Unix
// socket, whose account keeps it, as their settings say: the conversations already there as a job
// in the background, the new ones as they are written. It shows the imported sessions whose
// conversation another process still writes as live, read-only in the app meanwhile.
package importer

import (
	"context"
	"errors"
	"time"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
)

// ErrNotOwner is returned for a user the history of the machine does not belong to: it is imported
// for the default user alone, never for a person the service serves through the network, whatever
// their settings say.
var ErrNotOwner = errors.New("HISTORY_NOT_OWNED")

// Settings say how the history of this machine is imported for a user.
type Settings struct {
	// ImportExisting asks for the conversations already in the history.
	ImportExisting bool
	// AutoImport follows the new conversations as they are written.
	AutoImport bool
	// ExistingImportedAt is when an import of the existing conversations last went through to
	// the end; zero for never.
	ExistingImportedAt time.Time
	// FollowedAt is when the following of the new conversations last knew the history up to
	// date; zero for never. The conversations written since, while the service was stopped or
	// the following off, are caught up when it follows again.
	FollowedAt time.Time
}

// DefaultSettings are the settings of a user who never changed them: nothing existing imported,
// the new conversations followed.
var DefaultSettings = Settings{AutoImport: true}

// SettingsRepository keeps the settings of each user on this machine. Every call is scoped to a
// user.
type SettingsRepository interface {
	// Get returns the settings of the user, DefaultSettings when they never changed them.
	Get(ctx context.Context, userID string) (Settings, error)
	// Put stores the settings of the user; it fails with user.ErrNotFound for an unknown user.
	Put(ctx context.Context, userID string, settings Settings) error
}

// SettingsChange is a change of the settings; a nil field stays as it is.
type SettingsChange struct {
	ImportExisting *bool
	AutoImport     *bool
}

// JobStatus is the state of the import of the existing conversations of a user.
type JobStatus struct {
	// Running tells whether the import runs now.
	Running bool
	// Progress is how far it went.
	Progress history.Progress
	// Err is why it stopped early, once it stopped; nil when it went through.
	Err error
}

// Claims is told of the conversations the service records for the sessions of its users.
type Claims interface {
	// Claimed tells that a unit of work, once kept, recorded the conversation for a session of the
	// user. When the user is not the one the history belongs to, the session the import made of
	// the conversation before, between the moment its agent wrote it and the moment the service
	// recorded it, is released (history.Sink.Release): no write of the conversation may come to
	// release it otherwise. A failure is logged.
	Claimed(ctx context.Context, userID, conversationID string)
}

// Service imports the history for the default user of the machine.
type Service interface {
	Claims
	// Settings returns the settings of the user; ErrNotOwner for another user than the default
	// one.
	Settings(ctx context.Context, userID string) (Settings, error)
	// UpdateSettings changes the settings of the user and returns them. Asking for the existing
	// conversations starts their import in the background; no longer asking for them cancels it.
	// Following the new conversations again catches up in the background on those written while
	// it was off. It refuses another user than the default one with ErrNotOwner, changing
	// nothing.
	UpdateSettings(ctx context.Context, userID string, change SettingsChange) (Settings, error)
	// Progress returns the state of the running import of the user, else of the last one since
	// the service started, and whether there is one.
	Progress(userID string) (JobStatus, bool)
	// MarkLive sets IsLive on the imported sessions of the user whose conversation another
	// process still writes, among those an import showed live, and clears it on the others: the
	// service does not keep it, so the session service calls MarkLive on every session it
	// answers, for the app to show those read-only.
	MarkLive(ctx context.Context, userID string, sessions ...*hubloov1.Session) error
}
