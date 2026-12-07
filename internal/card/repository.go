package card

import (
	"context"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Record is the index of a card of a session: the card itself is the content of its item.
type Record struct {
	SessionID string
	CardID    string
	// Key names the card among those of its session, or is empty for a card without a key.
	Key    string
	ItemID string
	State  hubloov1.CardState
}

// Asset is a file a card holds, as the session uses it.
type Asset struct {
	ID        string
	MediaType string
	Name      string
	SHA256    string
	Size      int64
	Width     int32
	Height    int32
}

// Repository keeps the index of the cards of the sessions and the assets they hold. Every call is
// scoped to a user: the cards and assets of another user are never seen.
type Repository interface {
	// Put keeps r, in place of the card of the same session and id. A key another card of the
	// session already uses fails: callers look the key up with ByKey first.
	Put(ctx context.Context, userID string, r Record) error
	// Get returns the card of a session, or ErrCardNotFound.
	Get(ctx context.Context, userID, sessionID, cardID string) (Record, error)
	// ByKey returns the card of a session kept under key, or ErrCardNotFound.
	ByKey(ctx context.Context, userID, sessionID, key string) (Record, error)
	// Waiting returns the cards of a session whose tool waits for the user.
	Waiting(ctx context.Context, userID, sessionID string) ([]Record, error)
	// Copy gives the session into the cards of the session from whose item is a key of items, with
	// the item the key maps to and the same card id, key and state, and every asset of from under
	// the same ids; the bytes stay shared. The schema cannot tie an asset to a card, so the assets
	// are all copied, whichever cards are.
	Copy(ctx context.Context, userID, fromSessionID, intoSessionID string, items map[string]string) error
	// PutAsset keeps an asset of a session and its bytes, which the user keeps once whatever the
	// number of assets that hold them.
	PutAsset(ctx context.Context, userID, sessionID string, a Asset, data []byte) error
	// Asset returns an asset of a session with its bytes, or ErrCardNotFound.
	Asset(ctx context.Context, userID, sessionID, assetID string) (Asset, []byte, error)
	// DeleteAssets removes the assets of a session named by assetIDs, and the bytes of each once no
	// asset of the user holds them: those of another asset, of this session, another or a fork,
	// stay. An id the session does not hold is passed over.
	DeleteAssets(ctx context.Context, userID, sessionID string, assetIDs []string) error
	// AssetBytes returns the size of the assets of a session, each use counted.
	AssetBytes(ctx context.Context, userID, sessionID string) (int64, error)
}
