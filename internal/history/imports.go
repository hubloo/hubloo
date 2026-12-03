package history

import (
	"context"
	"errors"

	"github.com/hubloo/hubloo/internal/bus"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

var (
	// ErrNotImported is returned by a sink for a conversation whose session the import does not
	// own: a session the service runs itself, for this user or another, an imported one
	// relaunched since, or one the user or another deleted. Relaunching an imported session
	// deletes its import state in the unit of work that relaunches it, so that no import writes
	// into a session the service runs.
	ErrNotImported = errors.New("CONVERSATION_NOT_IMPORTED")
	// ErrConversationDeleted is returned by a sink, with ErrNotImported, for a conversation whose
	// session the user deleted.
	ErrConversationDeleted = errors.New("CONVERSATION_DELETED")
	// ErrImportNotFound is returned when the import owns no such session of the user.
	ErrImportNotFound = errors.New("IMPORT_NOT_FOUND")
)

// ImportState is where the import of a conversation into its session stopped.
type ImportState struct {
	// SessionID is the session the conversation was imported into.
	SessionID string
	// Cursor is the cursor of the last entries stored; nil when none were.
	Cursor Cursor
	// Open holds the item of each tool call still waiting for its result, by tool use id: the
	// result may come in a later import.
	Open map[string]string
	// Path, Size and Title are those of the description stored last: the path tells where to look
	// whether another process still writes the conversation. Size is zero while an import that
	// replaces the conversation is not through: its items are announced in bulk once it is.
	Path  string
	Size  int64
	Title string
}

// ImportRepository keeps the state of each import. The import owns a session while it has a state:
// deleting it hands the session over to the service, which runs it from then on. Every call is
// scoped to a user: a state of another user does not exist.
type ImportRepository interface {
	// Get returns the state of the import of a session, or ErrImportNotFound.
	Get(ctx context.Context, userID, sessionID string) (ImportState, error)
	// Put stores the state of the import of a session, replacing the one it had; it fails with
	// session.ErrNotFound when the session is not the user's.
	Put(ctx context.Context, userID string, state ImportState) error
	// Delete forgets the state of the import of a session; a session without one is left as it is.
	Delete(ctx context.Context, userID, sessionID string) error
}

// EntryTranslator turns the entries of the conversations of an executor into the items of their
// session.
type EntryTranslator interface {
	// Kind is the kind of the sessions the conversations become, that of their executor.
	Kind() string
	// Translate returns the items the entries make in the session, each once with its last
	// content, in the order they first appear; a new item has no identifier. open holds, by tool
	// use id, the tool calls of earlier entries still waiting for their result: Translate changes
	// those the entries complete, returns them among the items and takes them out of open, and
	// adds to open the calls the entries leave waiting. Entries it cannot read make nothing.
	Translate(sessionID string, entries []Entry, open map[string]*hubloov1.Item) []*hubloov1.Item
}

// Publisher hands the clients the durable events a unit of work journaled, in order, once it is
// kept: a client replaying the journal never misses them.
type Publisher func(userID string, events []*hubloov1.Event)

// PublishOnBus returns the Publisher that publishes each event on b as a frame of the stream.
func PublishOnBus(b bus.Bus) Publisher {
	return func(userID string, events []*hubloov1.Event) {
		for _, e := range events {
			b.Publish(userID, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: e}})
		}
	}
}
