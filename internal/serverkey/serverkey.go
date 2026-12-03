// Package serverkey holds the keys of the service: the signing key that proves it and the sealing
// key the secrets of the app are sealed for (docs/remote.md).
package serverkey

import (
	"context"
	"crypto"
	"errors"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// ErrUnsealable is returned when sealed bytes cannot be opened with the sealing key.
var ErrUnsealable = errors.New("UNSEALABLE")

// ServerKey keeps the keys of the service, made on first use: protected files today, the keychain
// or a TPM later.
type ServerKey interface {
	// Keys returns the public keys of the service, as Machine.keys carries them.
	Keys(ctx context.Context) (*hubloov1.ServerKeys, error)
	// KeyID returns the key id of the signing key, as a pairing code carries it.
	KeyID(ctx context.Context) (string, error)
	// Sign returns the signature (r‖s) by the signing key over digest, a SHA-256.
	Sign(ctx context.Context, digest []byte) ([]byte, error)
	// Signer returns the signing key as a crypto.Signer, for the mtls transport to make its
	// certificate with.
	Signer(ctx context.Context) (crypto.Signer, error)
	// Open opens bytes the app sealed for the sealing key with info (HPKE, docs/remote.md), or
	// fails with ErrUnsealable.
	Open(ctx context.Context, sealed []byte, info string) ([]byte, error)
}
