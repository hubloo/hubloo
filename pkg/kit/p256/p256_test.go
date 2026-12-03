package p256_test

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/pkg/kit/p256"
)

func newKey(t *testing.T) *ecdsa.PrivateKey {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	return key
}

func TestAPublicKeyGoesThroughItsDER(t *testing.T) {
	key := newKey(t)

	der, err := p256.MarshalPublicKey(&key.PublicKey)
	require.NoError(t, err)
	got, err := p256.ParsePublicKey(der)

	require.NoError(t, err)
	assert.True(t, got.Equal(&key.PublicKey))
}

func TestTheKeyIDIsTheDigestOfTheDER(t *testing.T) {
	der, err := p256.MarshalPublicKey(&newKey(t).PublicKey)
	require.NoError(t, err)
	sum := sha256.Sum256(der)

	got, err := p256.KeyID(der)

	require.NoError(t, err)
	assert.Equal(t, base64.RawURLEncoding.EncodeToString(sum[:]), got)
}

func TestOnlyP256KeysAreTaken(t *testing.T) {
	p384, err := ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	require.NoError(t, err)
	rsaKey, err := rsa.GenerateKey(rand.Reader, 2048)
	require.NoError(t, err)
	for _, pub := range []any{&p384.PublicKey, &rsaKey.PublicKey} {
		der, err := x509.MarshalPKIXPublicKey(pub)
		require.NoError(t, err)

		_, err = p256.KeyID(der)

		require.ErrorIs(t, err, p256.ErrNotP256)
	}
	_, err = p256.ParsePublicKey([]byte("not a key"))
	require.Error(t, err)
}

func TestASignatureIsVerifiedByItsKeyOnly(t *testing.T) {
	key, other := newKey(t), newKey(t)
	digest := sha256.Sum256([]byte("hubloo"))

	sig, err := p256.Sign(key, digest[:])
	require.NoError(t, err)

	assert.Len(t, sig, p256.SignatureSize)
	assert.True(t, p256.Verify(&key.PublicKey, digest[:], sig))
	assert.False(t, p256.Verify(&other.PublicKey, digest[:], sig))
	assert.False(t, p256.Verify(&key.PublicKey, digest[:], sig[:63]))
	other2 := sha256.Sum256([]byte("other"))
	assert.False(t, p256.Verify(&key.PublicKey, other2[:], sig))
}

func TestAKeyInAnotherEncodingIsRefused(t *testing.T) {
	der, err := p256.MarshalPublicKey(&newKey(t).PublicKey)
	require.NoError(t, err)
	// The same key with a NULL appended inside its outer SEQUENCE, which the parser of Go ignores.
	padded := append([]byte{der[0], der[1] + 2}, der[2:]...)
	padded = append(padded, 0x05, 0x00)
	_, err = x509.ParsePKIXPublicKey(padded)
	require.NoError(t, err, "the parser of Go takes the padded key")

	_, err = p256.ParsePublicKey(padded)
	require.ErrorIs(t, err, p256.ErrNotCanonical)
	_, err = p256.KeyID(padded)
	require.ErrorIs(t, err, p256.ErrNotCanonical)
}
