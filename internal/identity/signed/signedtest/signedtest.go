// Package signedtest signs requests as the app does (docs/remote.md), for the tests that reach the
// network listener. It builds the signature on its own, apart from the package it tests, so that a
// mistake in one is not repeated in the other.
package signedtest

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"io"
	"math/big"
	"net/http"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// Components are the components of the profile, in their order.
var Components = []string{"@method", "@path", "@query", "hubloo-machine", "content-digest"}

// Signer signs requests with a key of a person, for a machine.
type Signer struct {
	// Key is the key of the person.
	Key *ecdsa.PrivateKey
	// MachineID is the machine the requests are meant for, written in Hubloo-Machine.
	MachineID string
	// Now tells the time a signature is created at; time.Now when nil.
	Now func() time.Time
}

// NewSigner returns a Signer of a new key, for the machine machineID.
func NewSigner(t testing.TB, machineID string) *Signer {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	return &Signer{Key: key, MachineID: machineID}
}

// PublicKey returns the DER of the SubjectPublicKeyInfo of the key.
func (s *Signer) PublicKey(t testing.TB) []byte {
	t.Helper()
	der, err := p256.MarshalPublicKey(&s.Key.PublicKey)
	require.NoError(t, err)
	return der
}

// KeyID returns the key id of the key.
func (s *Signer) KeyID(t testing.TB) string {
	t.Helper()
	keyID, err := p256.KeyID(s.PublicKey(t))
	require.NoError(t, err)
	return keyID
}

// Params are the parameters of a signature; each left empty takes the value of the profile. Those
// that stray from the profile make a request the service must refuse.
type Params struct {
	// Label is the label of the signature; hubloo when empty.
	Label string
	// Components are the components the signature covers; Components when nil.
	Components []string
	// Created is when the signature was created; the clock of the Signer when zero.
	Created time.Time
	// Nonce is the nonce; 16 random bytes in base64url when empty.
	Nonce string
	// KeyID names the key; the one of the Signer when empty.
	KeyID string
	// Alg is the algorithm; ecdsa-p256-sha256 when empty.
	Alg string
	// Parameters, when set, are written after the components in place of the parameters of the
	// profile, such as `;nonce="…";created=…`.
	Parameters string
}

// Sign signs r as the app does: Hubloo-Machine, the Content-Digest of its body, Signature-Input
// and Signature. The body of r is read and put back.
func (s *Signer) Sign(t testing.TB, r *http.Request) {
	t.Helper()
	s.SignWith(t, r, Params{})
}

// SignWith signs r with the parameters p.
func (s *Signer) SignWith(t testing.TB, r *http.Request, p Params) {
	t.Helper()
	p = s.complete(t, p)
	body := readBody(t, r)
	digest := sha256.Sum256(body)
	r.Header.Set("Hubloo-Machine", s.MachineID)
	r.Header.Set("Content-Digest", "sha-256=:"+base64.StdEncoding.EncodeToString(digest[:])+":")
	quoted := make([]string, len(p.Components))
	for i, component := range p.Components {
		quoted[i] = strconv.Quote(component)
	}
	params := "(" + strings.Join(quoted, " ") + ")" + p.Parameters
	lines := make([]string, 0, len(p.Components)+1)
	for _, component := range p.Components {
		lines = append(lines, strconv.Quote(component)+": "+value(r, component))
	}
	lines = append(lines, `"@signature-params": `+params)
	sum := sha256.Sum256([]byte(strings.Join(lines, "\n")))
	sig, err := p256.Sign(s.Key, sum[:])
	require.NoError(t, err)
	r.Header.Set("Signature-Input", p.Label+"="+params)
	r.Header.Set("Signature", p.Label+"=:"+base64.StdEncoding.EncodeToString(sig)+":")
}

// complete fills what p leaves empty with the values of the profile.
func (s *Signer) complete(t testing.TB, p Params) Params {
	t.Helper()
	if p.Label == "" {
		p.Label = "hubloo"
	}
	if p.Components == nil {
		p.Components = Components
	}
	if p.Created.IsZero() {
		p.Created = time.Now()
		if s.Now != nil {
			p.Created = s.Now()
		}
	}
	if p.Nonce == "" {
		nonce := make([]byte, 16)
		_, err := rand.Read(nonce)
		require.NoError(t, err)
		p.Nonce = base64.RawURLEncoding.EncodeToString(nonce)
	}
	if p.KeyID == "" {
		p.KeyID = s.KeyID(t)
	}
	if p.Alg == "" {
		p.Alg = "ecdsa-p256-sha256"
	}
	if p.Parameters == "" {
		p.Parameters = ";created=" + strconv.FormatInt(p.Created.Unix(), 10) + `;nonce="` + p.Nonce +
			`";keyid="` + p.KeyID + `";alg="` + p.Alg + `"`
	}
	return p
}

// readBody reads the body of r and puts it back, for r to be sent or served.
func readBody(t testing.TB, r *http.Request) []byte {
	t.Helper()
	if r.Body == nil || r.Body == http.NoBody {
		return nil
	}
	body, err := io.ReadAll(r.Body)
	require.NoError(t, err)
	r.Body = io.NopCloser(bytes.NewReader(body))
	r.GetBody = func() (io.ReadCloser, error) { return io.NopCloser(bytes.NewReader(body)), nil }
	return body
}

// value returns the value of a component of r (RFC 9421, section 2).
func value(r *http.Request, component string) string {
	switch component {
	case "@method":
		return r.Method
	case "@path":
		if path := r.URL.EscapedPath(); path != "" {
			return path
		}
		return "/"
	case "@query":
		return "?" + r.URL.RawQuery
	default:
		lines := r.Header.Values(component)
		trimmed := make([]string, len(lines))
		for i, line := range lines {
			trimmed[i] = strings.TrimSpace(line)
		}
		return strings.Join(trimmed, ", ")
	}
}

// Certificate returns a self-signed TLS certificate of the key, its Leaf parsed, as the app
// presents on mtls.
func (s *Signer) Certificate(t testing.TB) tls.Certificate {
	t.Helper()
	template := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "hubloo"},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageClientAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &s.Key.PublicKey, s.Key)
	require.NoError(t, err)
	leaf, err := x509.ParseCertificate(der)
	require.NoError(t, err)
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: s.Key, Leaf: leaf}
}

// WithCertificate marks r as received over TLS from a client presenting cert, as mtls does.
func WithCertificate(r *http.Request, cert tls.Certificate) *http.Request {
	r.TLS = &tls.ConnectionState{Version: tls.VersionTLS13, HandshakeComplete: true, PeerCertificates: []*x509.Certificate{cert.Leaf}}
	return r
}
