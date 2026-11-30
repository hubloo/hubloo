// Package item knows the items of the sessions: the messages, actions and plans of a
// conversation, in the order the app shows them.
package item

import (
	"context"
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
	// Clear removes every item of a session, whose next item takes the first position again. It
	// fails with session.ErrNotFound when the session is not the user's.
	Clear(ctx context.Context, userID, sessionID string) error
}

// SearchText returns what the search indexes of an item: the text of the user and of the agent,
// the plans and the files the agent touched; never the output of a tool.
func SearchText(it *hubloov1.Item) string {
	switch content := it.GetContent().(type) {
	case *hubloov1.Item_UserMessage:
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
