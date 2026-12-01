// Package history reads the conversations an executor kept on this machine outside the service,
// watches them grow, and imports them into the service. It knows no executor: the formats live in
// the sub-packages named after them.
package history

import (
	"context"
	"encoding/json"
	"errors"
	"time"
)

// ErrConversationNotFound is returned for an identifier no conversation of the source holds.
var ErrConversationNotFound = errors.New("CONVERSATION_NOT_FOUND")

// ErrConversationRewritten is returned when a read starts past the end of a conversation: it was
// rewritten shorter since the cursor was taken, and only a read from the start makes sense.
var ErrConversationRewritten = errors.New("CONVERSATION_REWRITTEN")

// Conversation describes one conversation of the history, without its entries.
type Conversation struct {
	// ID is the identifier of the session on the executor's side: the key of the import.
	ID string
	// Cwd is the folder the conversation started in.
	Cwd string
	// Title is the title the user gave, else the one the executor generated, else the first
	// prompt cut short; empty when there is none.
	Title string
	// StartedAt and UpdatedAt are the times of the first and the last entry.
	StartedAt time.Time
	UpdatedAt time.Time
	// WrittenAt is when the executor last wrote any file of the conversation, the lines without a
	// time included, such as a rename; zero when the source cannot tell.
	WrittenAt time.Time
	// MessageCount counts the user and assistant messages.
	MessageCount int
	// Unreadable is set on a conversation listed without being read, its file unreadable: it
	// counts no message, yet its import is tried, and fails, rather than left out as empty.
	Unreadable bool
	// Path is the file the conversation is kept in.
	Path string
	// ContextTokens is the context the last call of the agent itself left filled, what it read,
	// from the cache or not, and wrote; zero when the source cannot tell. Model is the model of
	// that call.
	ContextTokens int64
	Model         string
	// Size measures what the executor wrote for the conversation; it grows with every line,
	// including the ones that only rename it, so a conversation whose size and title did not
	// change did not change.
	Size int64
}

// Role is who an entry comes from.
type Role string

// The roles of the entries.
const (
	RoleUser      Role = "user"
	RoleAssistant Role = "assistant"
	// RoleSystem covers what the executor itself adds to a conversation: notices, injected
	// context.
	RoleSystem Role = "system"
)

// Entry is one entry of a conversation: its raw form, kept as the executor wrote it, and the few
// fields every executor has.
type Entry struct {
	Raw        json.RawMessage
	Role       Role
	UUID       string
	ParentUUID string
	Timestamp  time.Time
	// Subagent is set on the entries a sub-agent wrote, and AgentID names the sub-agent within
	// the conversation.
	Subagent bool
	AgentID  string
	// ToolUseID is the tool call of the conversation that started the sub-agent, when the
	// executor kept it: the live runs of the service name their sub-agents after it.
	ToolUseID string
}

// Cursor is where a read of a conversation stopped, as an opaque position per file of the
// conversation: reading again from a cursor returns only what was written after it.
type Cursor map[string]int64

// Batch is a run of entries read together, with the cursor right after the last of them, so that
// a long conversation is never held whole in memory.
type Batch struct {
	Entries []Entry
	Cursor  Cursor
}

// ReadResult sums up a read.
type ReadResult struct {
	// Cursor is where the read stopped: after the last complete line of each file.
	Cursor Cursor
	// Malformed counts the lines that could not be read: broken JSON, or too long.
	Malformed int
	// Skipped counts the lines that are well formed but are no entry of the conversation:
	// bookkeeping of the executor, or kinds this build does not know.
	Skipped int
}

// Source reads the history an executor keeps on this machine.
type Source interface {
	// List returns every conversation of the history; none when the executor never ran here.
	List(ctx context.Context) ([]Conversation, error)
	// Get returns the conversation with this identifier.
	Get(ctx context.Context, id string) (Conversation, error)
	// Read hands the entries of the conversation, as List or Get described it, written after from
	// (nil for all of them) to handle, in batches in the order they were written, and stops at
	// the first error of handle. It returns ErrConversationRewritten, before handing anything,
	// when from is past the end.
	Read(ctx context.Context, conv Conversation, from Cursor, handle func(Batch) error) (ReadResult, error)
}

// ChangeKind tells what happened to a conversation.
type ChangeKind string

// The kinds of change.
const (
	ChangeCreated  ChangeKind = "created"
	ChangeAppended ChangeKind = "appended"
)

// Change is a conversation that appeared or grew.
type Change struct {
	Kind           ChangeKind
	ConversationID string
	Path           string
}

// Watcher follows the history as other processes write it.
type Watcher interface {
	// Watch reports the conversations that appear or grow until ctx is done, then closes the
	// channel. A history that does not exist yet is waited for. The writes between two looks at
	// the history are reported once. A new conversation is reported once two looks in a row saw
	// it, which leaves the process that created it the time to claim it.
	Watch(ctx context.Context) (<-chan Change, error)
	// IsLive tells whether another process is still writing the conversation: it was written
	// within the live window. It looks at conv.Path, the file a listing or a change gave, and
	// looks the conversation up by conv.ID only when the path is empty.
	IsLive(ctx context.Context, conv Conversation) (bool, error)
}
