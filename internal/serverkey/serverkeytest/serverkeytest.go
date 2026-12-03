// Package serverkeytest is the contract every ServerKey passes, and the sealing the app does, for
// the tests of what opens its secrets.
package serverkeytest

import (
	"bytes"
	"crypto"
	"crypto/ecdsa"
	"crypto/hpke"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"math/big"
	"net"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/serverkey"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// Info is the info the app seals the secrets of a session with.
const Info = "hubloo-session-secrets-v1"

// Seal seals plaintext for sealingPublicKey, the DER of the SubjectPublicKeyInfo of a sealing key,
// with info, as the app does (HPKE base mode, docs/remote.md): the encapsulated key followed by the
// ciphertext.
func Seal(sealingPublicKey []byte, info string, plaintext []byte) ([]byte, error) {
	key, err := p256.ParsePublicKey(sealingPublicKey)
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	exchange, err := key.ECDH()
	if err != nil {
		return nil, fmt.Errorf("convert the sealing key: %w", err)
	}
	recipient, err := hpke.NewDHKEMPublicKey(exchange)
	if err != nil {
		return nil, fmt.Errorf("take the sealing key: %w", err)
	}
	sealed, err := hpke.Seal(recipient, hpke.HKDFSHA256(), hpke.AES256GCM(), []byte(info), plaintext)
	if err != nil {
		return nil, fmt.Errorf("seal: %w", err)
	}
	return sealed, nil
}

// Run runs the contract against the ServerKeys open returns, each one new and with keys of its own.
func Run(t *testing.T, open func(t *testing.T) serverkey.ServerKey) {
	t.Helper()

	t.Run("publishes two keys of P-256, the sealing one signed by the signing one", func(t *testing.T) {
		keys, err := open(t).Keys(t.Context())
		require.NoError(t, err)

		signing, err := p256.ParsePublicKey(keys.GetSigningPublicKey())
		require.NoError(t, err)
		_, err = p256.ParsePublicKey(keys.GetSealingPublicKey())
		require.NoError(t, err)
		assert.NotEqual(t, keys.GetSigningPublicKey(), keys.GetSealingPublicKey())
		assert.True(t, p256.Verify(signing, serverkey.SealingKeyDigest(keys.GetSealingPublicKey()), keys.GetSealingKeySignature()))
		bare := sha256.Sum256(keys.GetSealingPublicKey())
		assert.False(t, p256.Verify(signing, bare[:], keys.GetSealingKeySignature()), "the signature is bound to its context")
	})

	t.Run("names the signing key by its key id", func(t *testing.T) {
		key := open(t)
		keys, err := key.Keys(t.Context())
		require.NoError(t, err)

		got, err := key.KeyID(t.Context())

		require.NoError(t, err)
		want, err := p256.KeyID(keys.GetSigningPublicKey())
		require.NoError(t, err)
		assert.Equal(t, want, got)
	})

	t.Run("signs a digest with the signing key", func(t *testing.T) {
		key := open(t)
		keys, err := key.Keys(t.Context())
		require.NoError(t, err)
		digest := sha256.Sum256([]byte("hubloo"))

		sig, err := key.Sign(t.Context(), digest[:])

		require.NoError(t, err)
		assert.Len(t, sig, p256.SignatureSize)
		signing, err := p256.ParsePublicKey(keys.GetSigningPublicKey())
		require.NoError(t, err)
		assert.True(t, p256.Verify(signing, digest[:], sig))
		other := sha256.Sum256([]byte("other"))
		assert.False(t, p256.Verify(signing, other[:], sig))
	})

	t.Run("signs nothing but a SHA-256", func(t *testing.T) {
		key := open(t)

		for _, digest := range [][]byte{nil, []byte("short"), make([]byte, sha256.Size+1)} {
			_, err := key.Sign(t.Context(), digest)

			require.ErrorIs(t, err, serverkey.ErrInvalidDigest)
		}
	})

	t.Run("keeps its keys from one call to the next", func(t *testing.T) {
		key := open(t)

		first, err := key.Keys(t.Context())
		require.NoError(t, err)
		second, err := key.Keys(t.Context())
		require.NoError(t, err)

		assert.True(t, proto.Equal(first, second))
	})

	t.Run("gives each store keys of its own", func(t *testing.T) {
		first, err := open(t).Keys(t.Context())
		require.NoError(t, err)
		second, err := open(t).Keys(t.Context())
		require.NoError(t, err)

		assert.NotEqual(t, first.GetSigningPublicKey(), second.GetSigningPublicKey())
		assert.NotEqual(t, first.GetSealingPublicKey(), second.GetSealingPublicKey())
	})

	t.Run("keeps its keys from the callers", func(t *testing.T) {
		key := open(t)
		keys, err := key.Keys(t.Context())
		require.NoError(t, err)
		kept := proto.CloneOf(keys)

		keys.GetSigningPublicKey()[0] ^= 0xff
		keys.GetSealingPublicKey()[0] ^= 0xff
		keys.GetSealingKeySignature()[0] ^= 0xff
		again, err := key.Keys(t.Context())

		require.NoError(t, err)
		assert.True(t, proto.Equal(kept, again))
	})

	t.Run("gives the signing key as a signer", func(t *testing.T) {
		key := open(t)
		keys, err := key.Keys(t.Context())
		require.NoError(t, err)
		digest := sha256.Sum256([]byte("hubloo"))

		signer, err := key.Signer(t.Context())

		require.NoError(t, err)
		public, err := x509.MarshalPKIXPublicKey(signer.Public())
		require.NoError(t, err)
		assert.Equal(t, keys.GetSigningPublicKey(), public)
		sig, err := signer.Sign(rand.Reader, digest[:], crypto.SHA256)
		require.NoError(t, err)
		signing, err := p256.ParsePublicKey(keys.GetSigningPublicKey())
		require.NoError(t, err)
		assert.True(t, ecdsa.VerifyASN1(signing, digest[:], sig))
	})

	t.Run("signs a certificate a TLS 1.3 server serves", func(t *testing.T) {
		key := open(t)
		keys, err := key.Keys(t.Context())
		require.NoError(t, err)
		signer, err := key.Signer(t.Context())
		require.NoError(t, err)
		template := &x509.Certificate{
			SerialNumber: big.NewInt(1), NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
			KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		}
		der, err := x509.CreateCertificate(rand.Reader, template, template, signer.Public(), signer)
		require.NoError(t, err)

		version := handshake(t, tls.Certificate{Certificate: [][]byte{der}, PrivateKey: signer}, keys.GetSigningPublicKey())

		assert.Equal(t, uint16(tls.VersionTLS13), version)
	})

	t.Run("opens what the app sealed for its sealing key", func(t *testing.T) {
		key := open(t)
		keys, err := key.Keys(t.Context())
		require.NoError(t, err)
		sealed, err := Seal(keys.GetSealingPublicKey(), Info, []byte("secrets"))
		require.NoError(t, err)

		got, err := key.Open(t.Context(), sealed, Info)

		require.NoError(t, err)
		assert.Equal(t, []byte("secrets"), got)
	})

	t.Run("refuses what it cannot open", func(t *testing.T) {
		key := open(t)
		keys, err := key.Keys(t.Context())
		require.NoError(t, err)
		sealed, err := Seal(keys.GetSealingPublicKey(), Info, []byte("secrets"))
		require.NoError(t, err)
		otherKeys, err := open(t).Keys(t.Context())
		require.NoError(t, err)
		forOther, err := Seal(otherKeys.GetSealingPublicKey(), Info, []byte("secrets"))
		require.NoError(t, err)
		tampered := bytes.Clone(sealed)
		tampered[len(tampered)-1] ^= 0x01

		for name, c := range map[string]struct {
			sealed []byte
			info   string
		}{
			"another info":       {sealed, "hubloo-other-v1"},
			"tampered":           {tampered, Info},
			"cut short":          {sealed[:len(sealed)-1], Info},
			"no ciphertext":      {sealed[:65], Info},
			"empty":              {nil, Info},
			"for another key":    {forOther, Info},
			"not a key at first": {append(make([]byte, 65), sealed[65:]...), Info},
		} {
			_, err := key.Open(t.Context(), c.sealed, c.info)

			require.ErrorIs(t, err, serverkey.ErrUnsealable, name)
		}
	})
}

// handshake runs a TLS 1.3 handshake between a server of cert and a client that pins the key of
// the server to signingKey, as the app does, and returns the version they agreed on.
func handshake(t *testing.T, cert tls.Certificate, signingKey []byte) uint16 {
	t.Helper()
	serverConn, clientConn := net.Pipe()
	t.Cleanup(func() { _ = serverConn.Close(); _ = clientConn.Close() })
	server := tls.Server(serverConn, &tls.Config{
		Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS13, NextProtos: []string{"http/1.1"},
	})
	client := tls.Client(clientConn, &tls.Config{
		// The app trusts no authority for a service: it pins the key, checked below.
		InsecureSkipVerify: true, //nolint:gosec // the key of the server is pinned in VerifyConnection
		MinVersion:         tls.VersionTLS13,
		NextProtos:         []string{"http/1.1"},
		VerifyConnection: func(state tls.ConnectionState) error {
			if len(state.PeerCertificates) == 0 {
				return errors.New("no certificate")
			}
			spki, err := x509.MarshalPKIXPublicKey(state.PeerCertificates[0].PublicKey)
			if err != nil || !bytes.Equal(spki, signingKey) {
				return errors.New("not the pinned key")
			}
			return nil
		},
	})
	served := make(chan error, 1)
	go func() { served <- server.HandshakeContext(t.Context()) }()
	require.NoError(t, client.HandshakeContext(t.Context()))
	require.NoError(t, <-served)
	state := client.ConnectionState()
	assert.Equal(t, "http/1.1", state.NegotiatedProtocol)
	return state.Version
}
