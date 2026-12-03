// Package serverkey holds the keys of the service: the signing key that proves it and the sealing
// key the secrets of the app are sealed for (docs/remote.md).
package serverkey

import (
	"context"
	"crypto"
	"crypto/sha256"
	"errors"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

var (
	// ErrUnsealable is returned when sealed bytes cannot be opened with the sealing key.
	ErrUnsealable = errors.New("UNSEALABLE")
	// ErrInvalidKey is returned when a stored key is not an ECDSA P-256 private key.
	ErrInvalidKey = errors.New("INVALID_KEY")
	// ErrKeyExposed is returned when a stored key can be read by someone other than its owner.
	ErrKeyExposed = errors.New("KEY_EXPOSED")
	// ErrInvalidDigest is returned when Sign is given anything but a SHA-256.
	ErrInvalidDigest = errors.New("INVALID_DIGEST")
)

// HelloChallengeSize is the size of the challenge a client sends for the service to prove itself
// in the Hello, in bytes.
const HelloChallengeSize = 32

// The tags that open what the signing key signs, so that a signature made for one purpose proves
// nothing for another.
const (
	sealingKeyTag = "hubloo-sealing-key-v1"
	helloTag      = "hubloo-hello-v1"
)

// Opener opens what the app sealed for the sealing key of the service: what a ServerKey does for
// those who need nothing else of it. Every ServerKey is one, held to it by serverkeytest.
type Opener interface {
	// Open opens bytes the app sealed for the sealing key with info (HPKE, docs/remote.md), or
	// fails with ErrUnsealable.
	Open(ctx context.Context, sealed []byte, info string) ([]byte, error)
}

// ServerKey keeps the keys of the service, made on first use: protected files today, the keychain
// or a TPM later.
type ServerKey interface {
	Opener
	// Keys returns the public keys of the service, as Machine.keys carries them: the sealing key
	// signed by the signing key over SealingKeyDigest.
	Keys(ctx context.Context) (*hubloov1.ServerKeys, error)
	// KeyID returns the key id of the signing key, as a pairing code carries it.
	KeyID(ctx context.Context) (string, error)
	// Sign returns the signature (r‖s) by the signing key over digest, a SHA-256, or fails with
	// ErrInvalidDigest for anything of another size.
	Sign(ctx context.Context, digest []byte) ([]byte, error)
	// Signer returns the signing key as a crypto.Signer, for the mtls transport to make its
	// certificate with.
	Signer(ctx context.Context) (crypto.Signer, error)
}

// SealingKeyDigest returns what the signing key signs to vouch for the sealing key, given as the
// DER of its SubjectPublicKeyInfo: the SHA-256 of "hubloo-sealing-key-v1" ‖ sealingPublicKey.
func SealingKeyDigest(sealingPublicKey []byte) []byte {
	return digest(sealingKeyTag, sealingPublicKey)
}

// HelloDigest returns what the signing key signs to prove the service in the Hello of a stream:
// the SHA-256 of "hubloo-hello-v1" ‖ challenge ‖ machineID.
func HelloDigest(challenge []byte, machineID string) []byte {
	return digest(helloTag, challenge, []byte(machineID))
}

// digest returns the SHA-256 of tag followed by parts.
func digest(tag string, parts ...[]byte) []byte {
	h := sha256.New()
	h.Write([]byte(tag))
	for _, part := range parts {
		h.Write(part)
	}
	return h.Sum(nil)
}
