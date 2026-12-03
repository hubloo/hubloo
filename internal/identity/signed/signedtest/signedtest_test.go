package signedtest_test

import (
	"crypto/ecdsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/identity/signed/signedtest"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// vectors are the parts of testdata/remote-vectors.json the signed requests need.
type vectors struct {
	MachineID string `json:"machine_id"`
	Person    struct {
		PrivateKey string `json:"private_key_pkcs8"`
		KeyID      string `json:"key_id"`
	} `json:"person"`
	SignedRequests []struct {
		Method         string `json:"method"`
		Path           string `json:"path"`
		Query          string `json:"query"`
		Body           string `json:"body"`
		Created        int64  `json:"created"`
		Nonce          string `json:"nonce"`
		ContentDigest  string `json:"content_digest"`
		SignatureInput string `json:"signature_input"`
		SignatureBase  string `json:"signature_base"`
	} `json:"signed_requests"`
}

func load(t *testing.T) vectors {
	t.Helper()
	raw, err := os.ReadFile("../../../../testdata/remote-vectors.json")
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

func signature(t *testing.T, r *http.Request) []byte {
	t.Helper()
	value, found := strings.CutPrefix(r.Header.Get("Signature"), "hubloo=:")
	require.True(t, found)
	return decode(t, strings.TrimSuffix(value, ":"))
}

func TestSignSignsTheVectorsAsTheAppDoes(t *testing.T) {
	v := load(t)
	parsed, err := x509.ParsePKCS8PrivateKey(decode(t, v.Person.PrivateKey))
	require.NoError(t, err)
	key, ok := parsed.(*ecdsa.PrivateKey)
	require.True(t, ok)
	signer := &signedtest.Signer{Key: key, MachineID: v.MachineID}
	require.Equal(t, v.Person.KeyID, signer.KeyID(t))

	for _, vector := range v.SignedRequests {
		target := vector.Path
		if vector.Query != "" {
			target += "?" + vector.Query
		}
		r := httptest.NewRequestWithContext(t.Context(), vector.Method, target, strings.NewReader(string(decode(t, vector.Body))))

		signer.SignWith(t, r, signedtest.Params{Created: time.Unix(vector.Created, 0), Nonce: vector.Nonce})

		assert.Equal(t, v.MachineID, r.Header.Get("Hubloo-Machine"))
		assert.Equal(t, vector.ContentDigest, r.Header.Get("Content-Digest"))
		assert.Equal(t, vector.SignatureInput, r.Header.Get("Signature-Input"))
		sum := sha256.Sum256([]byte(vector.SignatureBase))
		assert.True(t, p256.Verify(&key.PublicKey, sum[:], signature(t, r)), "signed over the base of the vector")
	}
}

func TestSignPutsTheBodyBack(t *testing.T) {
	signer := signedtest.NewSigner(t, "mch_01")
	r := httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/sessions", strings.NewReader(`{"title":"x"}`))

	signer.Sign(t, r)

	body, err := io.ReadAll(r.Body)
	require.NoError(t, err)
	assert.JSONEq(t, `{"title":"x"}`, string(body))
	again, err := r.GetBody()
	require.NoError(t, err)
	body, err = io.ReadAll(again)
	require.NoError(t, err)
	assert.JSONEq(t, `{"title":"x"}`, string(body))
}

func TestSignTakesTheTimeOfTheSigner(t *testing.T) {
	signer := signedtest.NewSigner(t, "mch_01")
	signer.Now = func() time.Time { return time.Unix(1764769200, 0) }
	r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/machine", nil)

	signer.Sign(t, r)

	assert.Contains(t, r.Header.Get("Signature-Input"), ";created=1764769200;")
	assert.Equal(t, "sha-256=:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=:", r.Header.Get("Content-Digest"))
}

func TestSignWithStraysFromTheProfile(t *testing.T) {
	signer := signedtest.NewSigner(t, "mch_01")
	r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/machine", nil)
	r.Header.Add("X-Extra", " a ")
	r.Header.Add("X-Extra", "b")

	signer.SignWith(t, r, signedtest.Params{
		Label: "other", Components: []string{"@query", "x-extra"}, Parameters: `;nonce="n";created=1`,
	})

	assert.Equal(t, `other=("@query" "x-extra");nonce="n";created=1`, r.Header.Get("Signature-Input"))
	base := "\"@query\": ?\n\"x-extra\": a, b\n\"@signature-params\": (\"@query\" \"x-extra\");nonce=\"n\";created=1"
	sum := sha256.Sum256([]byte(base))
	value, found := strings.CutPrefix(r.Header.Get("Signature"), "other=:")
	require.True(t, found)
	assert.True(t, p256.Verify(&signer.Key.PublicKey, sum[:], decode(t, strings.TrimSuffix(value, ":"))))
}

func TestSignReadsAnEmptyPathAsTheRoot(t *testing.T) {
	signer := signedtest.NewSigner(t, "mch_01")
	r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/", nil)
	r.URL.Path = ""

	signer.SignWith(t, r, signedtest.Params{Components: []string{"@path"}, Parameters: ";created=1"})

	sum := sha256.Sum256([]byte("\"@path\": /\n\"@signature-params\": (\"@path\");created=1"))
	assert.True(t, p256.Verify(&signer.Key.PublicKey, sum[:], signature(t, r)))
}

func TestCertificateHoldsTheKeyOfTheSigner(t *testing.T) {
	signer := signedtest.NewSigner(t, "mch_01")
	r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/machine", nil)

	cert := signer.Certificate(t)
	signedtest.WithCertificate(r, cert)

	assert.Equal(t, signer.PublicKey(t), cert.Leaf.RawSubjectPublicKeyInfo)
	assert.Equal(t, cert.Certificate[0], cert.Leaf.Raw)
	require.NotNil(t, r.TLS)
	assert.Equal(t, []*x509.Certificate{cert.Leaf}, r.TLS.PeerCertificates)
}
