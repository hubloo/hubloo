package pairing_test

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/pairing"
)

type vector struct {
	Address     string `json:"address"`
	Code        string `json:"code"`
	CodeID      string `json:"code_id"`
	PersonKeyID string `json:"person_key_id"`
	Proof       string `json:"proof"`
	Secret      string `json:"secret"`
	ServerKeyID string `json:"server_key_id"`
}

func readVector(t *testing.T) vector {
	t.Helper()
	raw, err := os.ReadFile("../../testdata/remote-vectors.json")
	require.NoError(t, err)
	var v struct {
		Pairing vector `json:"pairing"`
	}
	require.NoError(t, json.Unmarshal(raw, &v))
	return v.Pairing
}

func decode(t *testing.T, s string) []byte {
	t.Helper()
	b, err := base64.StdEncoding.DecodeString(s)
	require.NoError(t, err)
	return b
}

func TestTheCodeOfTheVectorsGoesBothWays(t *testing.T) {
	v := readVector(t)
	want := &hubloov1.PairingCode{
		Address: v.Address, Mode: hubloov1.NetworkMode_NETWORK_MODE_MTLS, ServerKeyId: v.ServerKeyID,
		CodeId: v.CodeID, Secret: decode(t, v.Secret),
	}

	decoded, err := pairing.DecodeCode(v.Code)
	require.NoError(t, err)
	encoded, err := pairing.EncodeCode(want)
	require.NoError(t, err)

	assert.True(t, proto.Equal(want, decoded))
	assert.Equal(t, v.Code, encoded)
}

func TestTheProofOfTheVectorsHolds(t *testing.T) {
	v := readVector(t)

	got := pairing.Proof(decode(t, v.Secret), v.CodeID, v.ServerKeyID, v.PersonKeyID)

	assert.Equal(t, decode(t, v.Proof), got)
	assert.NotEqual(t, got, pairing.Proof(decode(t, v.Secret), v.CodeID, v.ServerKeyID, v.ServerKeyID))
}

func TestDecodeCodeRefusesWhatIsNotACode(t *testing.T) {
	for _, text := range []string{
		"", "hubloo2:" + strings.TrimPrefix(readVector(t).Code, pairing.CodePrefix), "hubloo1:not base64!",
		"hubloo1:" + base64.RawURLEncoding.EncodeToString([]byte{0xff, 0xff}),
	} {
		_, err := pairing.DecodeCode(text)

		require.ErrorIs(t, err, pairing.ErrInvalidArgument, text)
	}
}

func TestValidNameTakesLowercaseLettersDigitsAndThreeMarks(t *testing.T) {
	for _, name := range []string{"antoine", "leo.martin", "a", "dev-2_b", strings.Repeat("a", pairing.MaxNameLength)} {
		assert.True(t, pairing.ValidName(name), name)
	}
	for _, name := range []string{
		"", "Antoine", "léo", "a b", " antoine", "a\tb", "a/b", "a@b", strings.Repeat("a", pairing.MaxNameLength+1),
	} {
		assert.False(t, pairing.ValidName(name), "%q", name)
	}
}
