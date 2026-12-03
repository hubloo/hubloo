package eddsa_test

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/update"
	"github.com/hubloo/hubloo/internal/update/eddsa"
)

// A throwaway public key and its signature of a message, made with CryptoKit, as the keys of
// generate_keys and the signatures of sign_update are.
const (
	sparklePublicKey = "nDkR4fRNVPgV+4C4OwPr2+Z1eGjVYSSOx45PY7yYPTI="
	sparkleSignature = "CHjBQoXxeejHigDTJsYHCSrcCKCFERHSpvJRKKbVKZDkiMcFHGB6I+GyLhTTQkxiOaGUxN1uDtBKhTVjSTAuBQ=="
	sparkleMessage   = "Hubloo 1.5.0\n"
)

func TestVerifyAcceptsWhatTheKeySigned(t *testing.T) {
	public, private, err := ed25519.GenerateKey(rand.Reader)
	require.NoError(t, err)
	v, err := eddsa.New(base64.StdEncoding.EncodeToString(public))
	require.NoError(t, err)
	message := []byte("an archive")
	signature := base64.StdEncoding.EncodeToString(ed25519.Sign(private, message))

	require.NoError(t, v.Verify(message, signature))
	require.ErrorIs(t, v.Verify([]byte("another archive"), signature), update.ErrBadSignature)
	require.ErrorIs(t, v.Verify(message, "not base64!"), update.ErrBadSignature)
	require.ErrorIs(t, v.Verify(message, base64.StdEncoding.EncodeToString([]byte("short"))), update.ErrBadSignature)
}

func TestVerifyAcceptsASignatureOfSparkle(t *testing.T) {
	v, err := eddsa.New(sparklePublicKey)
	require.NoError(t, err)

	require.NoError(t, v.Verify([]byte(sparkleMessage), sparkleSignature))
}

func TestNewRefusesWhatIsNotAKey(t *testing.T) {
	for _, key := range []string{"", "not base64!", base64.StdEncoding.EncodeToString([]byte("short"))} {
		_, err := eddsa.New(key)

		require.ErrorIs(t, err, eddsa.ErrBadKey)
	}
}
