// Package eddsa checks the Ed25519 signatures of the updates, as Sparkle makes and checks them: the
// public key and the signatures in base64, a signature over the whole message.
package eddsa

import (
	"crypto/ed25519"
	"encoding/base64"
	"errors"
	"fmt"

	"github.com/hubloo/hubloo/internal/update"
)

// ErrBadKey is returned for a public key that is not the base64 of an Ed25519 key.
var ErrBadKey = errors.New("BAD_KEY")

type verifier struct {
	key ed25519.PublicKey
}

// New returns the SignatureVerifier of publicKey, the base64 of an Ed25519 public key, as
// generate_keys of Sparkle prints it.
func New(publicKey string) (update.SignatureVerifier, error) {
	key, err := base64.StdEncoding.DecodeString(publicKey)
	if err != nil || len(key) != ed25519.PublicKeySize {
		return nil, fmt.Errorf("the public key of the updates is not the base64 of an Ed25519 key: %w", ErrBadKey)
	}
	return &verifier{key: key}, nil
}

func (v *verifier) Verify(message []byte, signature string) error {
	sig, err := base64.StdEncoding.DecodeString(signature)
	if err != nil || len(sig) != ed25519.SignatureSize || !ed25519.Verify(v.key, message, sig) {
		return update.ErrBadSignature
	}
	return nil
}
