// Package p256 handles the ECDSA P-256 keys of the remote machines (docs/remote.md): public keys as
// the DER of their SubjectPublicKeyInfo, their key ids, and signatures as the raw r‖s of 64 bytes.
package p256

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"errors"
	"fmt"
	"math/big"
)

// SignatureSize is the size of a signature, r‖s.
const SignatureSize = 64

var (
	// ErrNotP256 is returned when a public key is not an ECDSA P-256 key.
	ErrNotP256 = errors.New("NOT_P256")
	// ErrNotCanonical is returned when the DER of a public key is not its one standard encoding:
	// the same key in another encoding would get another key id.
	ErrNotCanonical = errors.New("NOT_CANONICAL")
)

// ParsePublicKey returns the ECDSA P-256 key of der, the DER of a SubjectPublicKeyInfo with the
// uncompressed point, in its one standard encoding: a key in any other encoding is refused, so that
// a key has one key id only.
func ParsePublicKey(der []byte) (*ecdsa.PublicKey, error) {
	key, err := x509.ParsePKIXPublicKey(der)
	if err != nil {
		return nil, fmt.Errorf("parse the public key: %w", err)
	}
	ec, ok := key.(*ecdsa.PublicKey)
	if !ok || ec.Curve != elliptic.P256() {
		return nil, ErrNotP256
	}
	canonical, err := x509.MarshalPKIXPublicKey(ec)
	if err != nil {
		return nil, fmt.Errorf("marshal the public key: %w", err)
	}
	if !bytes.Equal(der, canonical) {
		return nil, ErrNotCanonical
	}
	return ec, nil
}

// MarshalPublicKey returns the DER of the SubjectPublicKeyInfo of key.
func MarshalPublicKey(key *ecdsa.PublicKey) ([]byte, error) {
	der, err := x509.MarshalPKIXPublicKey(key)
	if err != nil {
		return nil, fmt.Errorf("marshal the public key: %w", err)
	}
	return der, nil
}

// KeyID returns the key id of der: the SHA-256 of the DER of the SubjectPublicKeyInfo, base64url
// without padding. It fails when der is not an ECDSA P-256 key.
func KeyID(der []byte) (string, error) {
	if _, err := ParsePublicKey(der); err != nil {
		return "", err
	}
	sum := sha256.Sum256(der)
	return base64.RawURLEncoding.EncodeToString(sum[:]), nil
}

// Sign returns the signature r‖s by key over digest.
func Sign(key *ecdsa.PrivateKey, digest []byte) ([]byte, error) {
	r, s, err := ecdsa.Sign(rand.Reader, key, digest)
	if err != nil {
		return nil, fmt.Errorf("sign: %w", err)
	}
	sig := make([]byte, SignatureSize)
	r.FillBytes(sig[:SignatureSize/2])
	s.FillBytes(sig[SignatureSize/2:])
	return sig, nil
}

// Verify tells whether sig, r‖s, is a signature by key over digest.
func Verify(key *ecdsa.PublicKey, digest, sig []byte) bool {
	if len(sig) != SignatureSize {
		return false
	}
	r := new(big.Int).SetBytes(sig[:SignatureSize/2])
	s := new(big.Int).SetBytes(sig[SignatureSize/2:])
	return ecdsa.Verify(key, digest, r, s)
}
