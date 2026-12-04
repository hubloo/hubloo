package pairing_test

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"strconv"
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
	for _, name := range []string{"antoine", "leo.martin", "a", "dev-2_b", "_leo", "leo-", strings.Repeat("a", pairing.MaxNameLength)} {
		assert.True(t, pairing.ValidName(name), name)
	}
	for _, name := range []string{
		"", "Antoine", "léo", "a b", " antoine", "a\tb", "a/b", "a@b", strings.Repeat("a", pairing.MaxNameLength+1),
		"-h", "--user", ".", "..", ".leo",
	} {
		assert.False(t, pairing.ValidName(name), "%q", name)
	}
}

func TestNameOfReducesTheDisplayNameToAName(t *testing.T) {
	for displayName, want := range map[string]string{
		"Maxime":              "maxime",
		"Hélène":              "helene",
		"  Zoë  ":             "zoe",
		"Jean Pierre":         "jean-pierre",
		"Jean \t & \n Pierre": "jean-pierre",
		"O'Brien":             "obrien",
		"leo.martin_2":        "leo.martin_2",
		"Bjørn":               "bjrn",
		"-h":                  "h",
		"--user x":            "user-x",
		" .. ":                pairing.FallbackName,
		"_.Leo-.":             "leo",
		"Default":             pairing.FallbackName,
		"\uff2d\uff41\uff58":  "max",
		"\ufb01":              "fi",
		"\u216b":              "xii",
		strings.Repeat("a", pairing.MaxNameLength-1) + " b": strings.Repeat("a", pairing.MaxNameLength-1),
		"":                             pairing.FallbackName,
		"   ":                          pairing.FallbackName,
		"李":                            pairing.FallbackName,
		"🙂":                            pairing.FallbackName,
		strings.Repeat("Ab", 40):       strings.Repeat("ab", pairing.MaxNameLength/2),
		"\xff\xfeMaxime":               "maxime",
		"Ma" + "\u0301" + "xime\u200b": "maxime",
	} {
		got := pairing.NameOf(displayName, nil)

		assert.Equal(t, want, got, "%q", displayName)
		assert.True(t, pairing.ValidName(got), "%q", got)
	}
}

func TestNameOfLeavesNoMarkBeforeItsSuffix(t *testing.T) {
	base := strings.Repeat("a", pairing.MaxNameLength-3) + "-b"
	taken := map[string]bool{base: true}

	got := pairing.NameOf(base, taken)

	assert.Equal(t, strings.Repeat("a", pairing.MaxNameLength-3)+"-2", got)
}

func TestNameOfTakesTheFirstNameFree(t *testing.T) {
	long := strings.Repeat("a", pairing.MaxNameLength)
	taken := map[string]bool{"maxime": true, "maxime-2": true, "person": true, long: true}
	for n := 2; n < 10; n++ {
		taken[long[:pairing.MaxNameLength-2]+"-"+strconv.Itoa(n)] = true
	}

	assert.Equal(t, "maxime-3", pairing.NameOf("Maxime", taken))
	assert.Equal(t, "leo", pairing.NameOf("Leo", taken))
	assert.Equal(t, "person-2", pairing.NameOf("", taken))
	got := pairing.NameOf(long, taken)
	assert.Equal(t, long[:pairing.MaxNameLength-3]+"-10", got, "cut to leave room for the suffix")
	assert.True(t, pairing.ValidName(got))
}
