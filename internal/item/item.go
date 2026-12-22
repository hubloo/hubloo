// Package item knows the items of the sessions: the messages, actions and plans of a
// conversation, in the order the app shows them.
package item

import (
	"context"
	"encoding/json"
	"errors"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

const (
	// DefaultPageLimit is the size of a page of items when none is asked.
	DefaultPageLimit = 100
	// MaxPageLimit is the largest page of items.
	MaxPageLimit = 500
)

// ErrNotFound is returned when the item does not exist for the user.
var ErrNotFound = errors.New("ITEM_NOT_FOUND")

// ItemRepository stores the items. Every call is scoped to a user: an item of another user does
// not exist.
type ItemRepository interface {
	// Upsert stores an item of a session of the user. An item without an identifier is new: it
	// gets one, a creation time when it has none, and the position after the last item of its
	// session. An item with an identifier is known: it gets its new content and keeps its position
	// and creation time, and fails with ErrNotFound when it is not an item of the user in that
	// session, so that a caller can never probe the identifiers of other users. Either way it
	// returns its identifier, position and creation time in it. It fails with session.ErrNotFound
	// when the session is not the user's.
	Upsert(ctx context.Context, userID string, it *hubloov1.Item) error
	// Get returns an item, or ErrNotFound.
	Get(ctx context.Context, userID, itemID string) (*hubloov1.Item, error)
	// ListPage returns, oldest first, the last items of a session before a position (all of them
	// for 0), at most limit (DefaultPageLimit for 0, MaxPageLimit at most), and whether older ones
	// remain. It fails with session.ErrNotFound when the session is not the user's.
	ListPage(ctx context.Context, userID, sessionID string, before int64, limit int) ([]*hubloov1.Item, bool, error)
	// ListAgentPage is ListPage for the items of one agent of the session: those of the session's
	// own agent for an empty agentID, those of the sub-agent agentID otherwise. Whether older ones
	// remain counts that agent's items only.
	ListAgentPage(ctx context.Context, userID, sessionID, agentID string, before int64, limit int) ([]*hubloov1.Item, bool, error)
	// Clear removes every item of a session, and the files they touched; its next item takes the
	// position after the last one removed, so that a client never confuses an item removed with a
	// new one. Every call sees them removed at once; the storage may remove them in the
	// background. It fails with session.ErrNotFound when the session is not the user's.
	Clear(ctx context.Context, userID, sessionID string) error
}

// SearchText returns what the search indexes of an item: the text of the user and of the agent,
// the plans and the files the agent touched; never the output of a tool, nor a message no app shows.
func SearchText(it *hubloov1.Item) string {
	switch content := it.GetContent().(type) {
	case *hubloov1.Item_UserMessage:
		if content.UserMessage.GetHidden() {
			return ""
		}
		return content.UserMessage.GetText()
	case *hubloov1.Item_AgentText:
		return content.AgentText.GetText()
	case *hubloov1.Item_Plan:
		return content.Plan.GetText()
	case *hubloov1.Item_ToolCall:
		return content.ToolCall.GetFilePath()
	default:
		return ""
	}
}

// pathTools are the tools whose input names the one file they read or change.
var pathTools = map[string]bool{"Read": true, "Write": true, "Edit": true, "MultiEdit": true, "NotebookEdit": true}

// TouchedPath returns the file a tool call of an item read or changed, as the agent named it, and
// "" for any other item. The search finds the sessions by these paths. It reads the input of the
// call, which a read only names there, and falls back on the file the call changed when the input,
// cut to a reasonable size, is no longer JSON.
func TouchedPath(it *hubloov1.Item) string {
	call := it.GetToolCall()
	if call == nil {
		return ""
	}
	if pathTools[call.GetName()] {
		var input struct {
			FilePath     string `json:"file_path"`
			NotebookPath string `json:"notebook_path"`
		}
		if json.Unmarshal([]byte(call.GetInputJson()), &input) == nil {
			if input.FilePath != "" {
				return input.FilePath
			}
			if input.NotebookPath != "" {
				return input.NotebookPath
			}
		}
	}
	return call.GetFilePath()
}
