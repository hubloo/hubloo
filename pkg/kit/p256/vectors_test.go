package p256_test

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"os"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// vectors are the parts of testdata/remote-vectors.json whose signatures this package checks.
type vectors struct {
	MachineID string `json:"machine_id"`
	UserID    string `json:"user_id"`
	Person    struct {
		PublicKey string `json:"public_key"`
		KeyID     string `json:"key_id"`
	} `json:"person"`
	NewPersonKey struct {
		PublicKey string `json:"public_key"`
		KeyID     string `json:"key_id"`
	} `json:"new_person_key"`
	Server struct {
		SigningPublicKey    string `json:"signing_public_key"`
		SigningKeyID        string `json:"signing_key_id"`
		SealingPublicKey    string `json:"sealing_public_key"`
		SealingKeySignature string `json:"sealing_key_signature"`
	} `json:"server"`
	SignedRequests []struct {
		SignatureBase string `json:"signature_base"`
		Signature     string `json:"signature"`
	} `json:"signed_requests"`
	Hello struct {
		Challenge   string `json:"challenge"`
		ServerProof string `json:"server_proof"`
	} `json:"hello"`
	AddKey struct {
		Proof string `json:"proof"`
	} `json:"add_key"`
}

func decode(t *testing.T, s string) []byte {
	t.Helper()
	b, err := base64.StdEncoding.DecodeString(s)
	require.NoError(t, err)
	return b
}

func TestTheVectorsOfTheRemoteMachinesHold(t *testing.T) {
	raw, err := os.ReadFile("../../../testdata/remote-vectors.json")
	require.NoError(t, err)
	var v vectors
	require.NoError(t, json.Unmarshal(raw, &v))
	person, err := p256.ParsePublicKey(decode(t, v.Person.PublicKey))
	require.NoError(t, err)
	newKey, err := p256.ParsePublicKey(decode(t, v.NewPersonKey.PublicKey))
	require.NoError(t, err)
	server, err := p256.ParsePublicKey(decode(t, v.Server.SigningPublicKey))
	require.NoError(t, err)

	for key, want := range map[string]string{v.Person.PublicKey: v.Person.KeyID, v.NewPersonKey.PublicKey: v.NewPersonKey.KeyID, v.Server.SigningPublicKey: v.Server.SigningKeyID} {
		got, err := p256.KeyID(decode(t, key))
		require.NoError(t, err)
		assert.Equal(t, want, got)
	}
	for _, req := range v.SignedRequests {
		sig := strings.TrimSuffix(strings.TrimPrefix(req.Signature, "hubloo=:"), ":")
		digest := sha256.Sum256([]byte(req.SignatureBase))
		assert.True(t, p256.Verify(person, digest[:], decode(t, sig)), req.SignatureBase)
	}
	sealing := sha256.Sum256(append([]byte("hubloo-sealing-key-v1"), decode(t, v.Server.SealingPublicKey)...))
	assert.True(t, p256.Verify(server, sealing[:], decode(t, v.Server.SealingKeySignature)))
	challenge, err := base64.RawURLEncoding.DecodeString(v.Hello.Challenge)
	require.NoError(t, err)
	hello := sha256.Sum256([]byte("hubloo-hello-v1" + string(challenge) + v.MachineID))
	assert.True(t, p256.Verify(server, hello[:], decode(t, v.Hello.ServerProof)))
	add := sha256.Sum256([]byte("hubloo-add-key-v1" + v.MachineID + v.UserID + v.NewPersonKey.KeyID))
	assert.True(t, p256.Verify(newKey, add[:], decode(t, v.AddKey.Proof)))
}
