package serverkey_test

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"os"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/serverkey"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// vectors are the parts of testdata/remote-vectors.json the digests of the service sign.
type vectors struct {
	MachineID string `json:"machine_id"`
	Hello     struct {
		Challenge   string `json:"challenge"`
		Digest      string `json:"digest"`
		ServerProof string `json:"server_proof"`
	} `json:"hello"`
	Server struct {
		SigningPublicKey    string `json:"signing_public_key"`
		SealingPublicKey    string `json:"sealing_public_key"`
		SealingKeySignature string `json:"sealing_key_signature"`
	} `json:"server"`
}

func readVectors(t *testing.T) vectors {
	t.Helper()
	raw, err := os.ReadFile("../../testdata/remote-vectors.json")
	require.NoError(t, err)
	var v vectors
	require.NoError(t, json.Unmarshal(raw, &v))
	return v
}

func decode(t *testing.T, s string) []byte {
	t.Helper()
	b, err := base64.StdEncoding.DecodeString(s)
	require.NoError(t, err)
	return b
}

func TestTheSignatureOfTheSealingKeyOfTheVectorsSignsItsDigest(t *testing.T) {
	v := readVectors(t)
	signing, err := p256.ParsePublicKey(decode(t, v.Server.SigningPublicKey))
	require.NoError(t, err)
	sealing := decode(t, v.Server.SealingPublicKey)

	got := serverkey.SealingKeyDigest(sealing)

	assert.True(t, p256.Verify(signing, got, decode(t, v.Server.SealingKeySignature)))
	bare := sha256.Sum256(sealing)
	assert.NotEqual(t, bare[:], got, "the digest is bound to its tag")
}

func TestTheDigestOfTheHelloOfTheVectorsIsTheirs(t *testing.T) {
	v := readVectors(t)
	challenge, err := base64.RawURLEncoding.DecodeString(v.Hello.Challenge)
	require.NoError(t, err)
	require.Len(t, challenge, serverkey.HelloChallengeSize)

	got := serverkey.HelloDigest(challenge, v.MachineID)

	assert.Equal(t, decode(t, v.Hello.Digest), got)
	signing, err := p256.ParsePublicKey(decode(t, v.Server.SigningPublicKey))
	require.NoError(t, err)
	assert.True(t, p256.Verify(signing, got, decode(t, v.Hello.ServerProof)))
}
