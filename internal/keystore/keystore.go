// Package keystore holds the key of the service: the one secret that encrypts its database.
package keystore

import (
	"context"
	"errors"
)

// KeySize is the size of the key of the service, in bytes.
const KeySize = 32

var (
	// ErrInvalidKey is returned when the stored key is not a key of KeySize bytes.
	ErrInvalidKey = errors.New("INVALID_KEY")
	// ErrKeyExposed is returned when the stored key can be read by someone other than its owner.
	ErrKeyExposed = errors.New("KEY_EXPOSED")
)

// KeyStore keeps the key of the service: a protected file today, the keychain or a KMS later.
type KeyStore interface {
	// Key returns the key of the service, creating it on the first call.
	Key(ctx context.Context) ([]byte, error)
}
