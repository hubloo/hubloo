package user

import (
	"context"
	"errors"
	"time"
)

var (
	// ErrKeyNotFound is returned when a key is not registered, or is revoked.
	ErrKeyNotFound = errors.New("KEY_NOT_FOUND")
	// ErrKeyExists is returned when a key is already registered, for any user.
	ErrKeyExists = errors.New("KEY_EXISTS")
	// ErrLastKey is returned when revoking the last key of a user.
	ErrLastKey = errors.New("LAST_KEY")
)

// Key is a public key a user signs their requests with on the network listener (docs/remote.md).
type Key struct {
	// ID is the SHA-256 of the DER of its SubjectPublicKeyInfo, base64url without padding.
	ID string
	// UserID is the user the key belongs to.
	UserID string
	// PublicKey is the DER of its SubjectPublicKeyInfo, an ECDSA P-256 key.
	PublicKey []byte
	// CreateTime is when the key was registered.
	CreateTime time.Time
	// LastUsedTime is the last request signed with it; zero for never.
	LastUsedTime time.Time
}

// KeyRepository stores the keys of the users. Find and Touch take a key whatever its user, since a
// signed request finds its user through its key; every other method is scoped to a user. The keys
// of a user removed are never found, listed nor used.
type KeyRepository interface {
	// Add registers publicKey for the user and returns it. A key the user already holds is
	// returned as it is. ErrKeyExists when another user holds it, or when it was revoked: a key
	// revoked is never registered again. ErrNotFound for an unknown user, or one removed. A key in
	// another encoding than its one standard DER is refused (p256.ErrNotCanonical), so that it has
	// one key id only.
	Add(ctx context.Context, userID string, publicKey []byte) (*Key, error)
	// Find returns the key keyID, or ErrKeyNotFound when it is not registered or revoked.
	Find(ctx context.Context, keyID string) (*Key, error)
	// List returns the keys of the user that are not revoked, the first registered first.
	List(ctx context.Context, userID string) ([]*Key, error)
	// Revoke revokes a key of the user: ErrKeyNotFound when the user has no such key, ErrLastKey
	// when it is their last one.
	Revoke(ctx context.Context, userID, keyID string) error
	// RevokeAll revokes every key of the user.
	RevokeAll(ctx context.Context, userID string) error
	// DeleteAll forgets every key of the user, revoked ones included, as the user is removed: any of
	// them may then be registered again.
	DeleteAll(ctx context.Context, userID string) error
	// Touch records that the key signed a request at at.
	Touch(ctx context.Context, keyID string, at time.Time) error
}
