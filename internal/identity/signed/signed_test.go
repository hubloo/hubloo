package signed_test

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/identity/identitytest"
	"github.com/hubloo/hubloo/internal/identity/signed"
	"github.com/hubloo/hubloo/internal/identity/signed/signedtest"
	"github.com/hubloo/hubloo/internal/machine"
	machinemocks "github.com/hubloo/hubloo/internal/machine/mocks"
	"github.com/hubloo/hubloo/internal/user"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

const (
	machineID = "mch_01kbmz3t7ffqxbzvsd0e8h6p2c"
	// prompt is in the body of the requests: it never reaches the logs.
	prompt = "a prompt nobody logs"
)

// now is the time of the clock of the service in the tests.
var now = time.Unix(1764769200, 0)

// lockedBuffer collects the logs that the requests and the records of the uses of the keys write
// at once.
type lockedBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (l *lockedBuffer) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.buf.Write(p)
}

func (l *lockedBuffer) String() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.buf.String()
}

// fixture is a database holding a person, owner, whose key signer holds.
type fixture struct {
	keys   user.KeyRepository
	owner  string
	signer *signedtest.Signer
}

func setUp(t *testing.T) fixture {
	t.Helper()
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).Create(t.Context(), "antoine")
	require.NoError(t, err)
	f := fixture{keys: usersqlite.NewKeyRepository(db), owner: owner.ID, signer: newSigner(t)}
	f.register(t, f.signer)
	return f
}

// newSigner returns a signer of a new key for this machine, at the time of the tests.
func newSigner(t *testing.T) *signedtest.Signer {
	t.Helper()
	signer := signedtest.NewSigner(t, machineID)
	signer.Now = func() time.Time { return now }
	return signer
}

// register registers the key of signer for the owner.
func (f fixture) register(t *testing.T, signer *signedtest.Signer) {
	t.Helper()
	_, err := f.keys.Add(t.Context(), f.owner, signer.PublicKey(t))
	require.NoError(t, err)
}

func theMachine(t *testing.T) machine.MachineService {
	t.Helper()
	machines := machinemocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Id: machineID}, nil).Maybe()
	return machines
}

// identity returns a signed identity of the keys of f, at the time of the tests, stopped at the end
// of the test.
func (f fixture) identity(t *testing.T) (identity.Identity, *lockedBuffer) {
	t.Helper()
	return newIdentity(t, f.keys, theMachine(t), func() time.Time { return now })
}

func newIdentity(t *testing.T, keys user.KeyRepository, machines machine.MachineService, clock func() time.Time) (identity.Identity, *lockedBuffer) {
	t.Helper()
	logs := &lockedBuffer{}
	lc := fxtest.NewLifecycle(t)
	id := signed.NewWithClock(lc, keys, machines, zerolog.New(logs), clock)
	lc.RequireStart()
	t.Cleanup(lc.RequireStop)
	return id, logs
}

func post(t *testing.T) *http.Request {
	t.Helper()
	return httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/sessions?archived=true",
		strings.NewReader(`{"prompt":"`+prompt+`"}`))
}

// signedPost returns a request signed by signer with p.
func signedPost(t *testing.T, signer *signedtest.Signer, p signedtest.Params) *http.Request {
	t.Helper()
	r := post(t)
	signer.SignWith(t, r, p)
	return r
}

// retarget returns r sent to target, its headers and body kept.
func retarget(t *testing.T, r *http.Request, target string) *http.Request {
	t.Helper()
	body, err := io.ReadAll(r.Body)
	require.NoError(t, err)
	moved := httptest.NewRequestWithContext(t.Context(), r.Method, target, bytes.NewReader(body))
	moved.Header = r.Header.Clone()
	return moved
}

// params returns the parameters of the profile with created and nonce, in the order given.
func params(order []string, created int64, nonce, keyID string) string {
	values := map[string]string{
		"created": strconv.FormatInt(created, 10), "nonce": strconv.Quote(nonce),
		"keyid": strconv.Quote(keyID), "alg": `"ecdsa-p256-sha256"`,
	}
	var b strings.Builder
	for _, name := range order {
		b.WriteString(";" + name + "=" + values[name])
	}
	return b.String()
}

func nonceOf(n int) string {
	return base64.RawURLEncoding.EncodeToString(bytes.Repeat([]byte{7}, n))
}

func without(components []string, i int) []string {
	out := append([]string(nil), components[:i]...)
	return append(out, components[i+1:]...)
}

// errorReader fails every read.
type errorReader struct{}

func (errorReader) Read([]byte) (int, error) { return 0, errors.New("the client left") }

var signedNonce = regexp.MustCompile(`nonce="([^"]+)"`)

// assertNothingSecretLogged fails when the logs hold the signature, the nonce or the body of r.
func assertNothingSecretLogged(t *testing.T, logs string, r *http.Request) {
	t.Helper()
	assert.NotContains(t, logs, prompt)
	if _, sig, found := strings.Cut(r.Header.Get("Signature"), "=:"); found && len(sig) > 8 {
		assert.NotContains(t, logs, strings.TrimSuffix(sig, ":"))
	}
	if match := signedNonce.FindStringSubmatch(r.Header.Get("Signature-Input")); match != nil {
		assert.NotContains(t, logs, match[1])
	}
}

func TestARequestSignedByAKeyOfAPersonActsForThem(t *testing.T) {
	f := setUp(t)
	id, logs := f.identity(t)
	r := signedPost(t, f.signer, signedtest.Params{})

	got, err := id.UserID(r)

	require.NoError(t, err)
	assert.Equal(t, f.owner, got)
	body, err := io.ReadAll(r.Body)
	require.NoError(t, err)
	assert.JSONEq(t, `{"prompt":"`+prompt+`"}`, string(body), "the body is left for the handler")
	assert.Empty(t, logs.String())
}

func TestTheSignedRequestsOfTheVectorsAreAccepted(t *testing.T) {
	raw, err := os.ReadFile("../../../testdata/remote-vectors.json")
	require.NoError(t, err)
	var v struct {
		MachineID string `json:"machine_id"`
		Person    struct {
			PublicKey string `json:"public_key"`
		} `json:"person"`
		SignedRequests []struct {
			Method         string `json:"method"`
			Path           string `json:"path"`
			Query          string `json:"query"`
			Body           string `json:"body"`
			Created        int64  `json:"created"`
			ContentDigest  string `json:"content_digest"`
			SignatureInput string `json:"signature_input"`
			Signature      string `json:"signature"`
		} `json:"signed_requests"`
	}
	require.NoError(t, json.Unmarshal(raw, &v))
	require.Equal(t, machineID, v.MachineID)
	public, err := base64.StdEncoding.DecodeString(v.Person.PublicKey)
	require.NoError(t, err)
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).Create(t.Context(), "person")
	require.NoError(t, err)
	keys := usersqlite.NewKeyRepository(db)
	_, err = keys.Add(t.Context(), owner.ID, public)
	require.NoError(t, err)
	require.NotEmpty(t, v.SignedRequests)

	for _, vector := range v.SignedRequests {
		body, err := base64.StdEncoding.DecodeString(vector.Body)
		require.NoError(t, err)
		target := vector.Path
		if vector.Query != "" {
			target += "?" + vector.Query
		}
		r := httptest.NewRequestWithContext(t.Context(), vector.Method, target, bytes.NewReader(body))
		r.Header.Set("Hubloo-Machine", v.MachineID)
		r.Header.Set("Content-Digest", vector.ContentDigest)
		r.Header.Set("Signature-Input", vector.SignatureInput)
		r.Header.Set("Signature", vector.Signature)
		id, _ := newIdentity(t, keys, theMachine(t), func() time.Time { return time.Unix(vector.Created, 0) })

		got, err := id.UserID(r)

		require.NoError(t, err, target)
		assert.Equal(t, owner.ID, got)
	}
}

// refused is a request the identity refuses, and why.
type refused struct {
	reason string
	build  func(t *testing.T) *http.Request
}

func TestARequestIsRefusedWhenItStraysFromTheProfile(t *testing.T) {
	f := setUp(t)
	keyID := f.signer.KeyID(t)
	stranger := newSigner(t)
	revoked := newSigner(t)
	f.register(t, revoked)
	_, err := f.keys.Add(t.Context(), f.owner, newSigner(t).PublicKey(t))
	require.NoError(t, err)
	require.NoError(t, f.keys.Revoke(t.Context(), f.owner, revoked.KeyID(t)))
	elsewhere := *f.signer
	elsewhere.MachineID = "mch_01kbmz3t7ffqxbzvsd0e8h6p2d"
	order := []string{"created", "nonce", "keyid", "alg"}
	created := now.Unix()
	nonce := nonceOf(16)

	cases := map[string]refused{
		"unsigned": {"signature input is not one signature labelled hubloo", post},
		"without Signature-Input": {"signature input is not one signature labelled hubloo", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Del("Signature-Input")
			return r
		}},
		"without Signature": {"signature is not one signature labelled hubloo", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Del("Signature")
			return r
		}},
		"without Hubloo-Machine": {"meant for another machine", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Del("Hubloo-Machine")
			return r
		}},
		"without Content-Digest": {"content digest is not the one of the body", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Del("Content-Digest")
			return r
		}},
		"with the components in another order": {"does not cover the components of the profile", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{
				Components: []string{"@path", "@method", "@query", "hubloo-machine", "content-digest"},
			})
		}},
		"with one more component": {"does not cover the components of the profile", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{Components: append(append([]string(nil), signedtest.Components...), "@authority")})
		}},
		"with the parameters in another order": {"parameters of the signature are not those of the profile", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{Parameters: params([]string{"nonce", "created", "keyid", "alg"}, created, nonce, keyID)})
		}},
		"without alg": {"parameters of the signature are not those of the profile", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{Parameters: params(order[:3], created, nonce, keyID)})
		}},
		"with one more parameter": {"parameters of the signature are not those of the profile", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{Parameters: params(order, created, nonce, keyID) + ";expires=" + strconv.FormatInt(created+60, 10)})
		}},
		"with another algorithm": {"is not ecdsa-p256-sha256", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{Alg: "rsa-pss-sha512"})
		}},
		"under another label": {"signature input is not one signature labelled hubloo", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{Label: "other"})
		}},
		"with two signature inputs labelled hubloo": {"signature input is not one signature labelled hubloo", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Add("Signature-Input", r.Header.Get("Signature-Input"))
			return r
		}},
		"with a second signature input under another label": {"signature input is not one signature labelled hubloo", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Set("Signature-Input", r.Header.Get("Signature-Input")+`, other=("@method");created=1`)
			return r
		}},
		"with a second signature under another label": {"signature is not one signature labelled hubloo", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Add("Signature", "other=:"+base64.StdEncoding.EncodeToString(make([]byte, 64))+":")
			return r
		}},
		"with a signature input labelled hubloo without a value": {"signature input is not one signature labelled hubloo", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Set("Signature-Input", "hubloo")
			return r
		}},
		"with another method": {"does not verify", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Method = http.MethodPut
			return r
		}},
		"on another path": {"does not verify", func(t *testing.T) *http.Request {
			return retarget(t, signedPost(t, f.signer, signedtest.Params{}), "/v1/projects?archived=true")
		}},
		"with another query": {"does not verify", func(t *testing.T) *http.Request {
			return retarget(t, signedPost(t, f.signer, signedtest.Params{}), "/v1/sessions?archived=false")
		}},
		"for another machine": {"meant for another machine", func(t *testing.T) *http.Request {
			return signedPost(t, &elsewhere, signedtest.Params{})
		}},
		"with Hubloo-Machine changed": {"meant for another machine", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Set("Hubloo-Machine", elsewhere.MachineID)
			return r
		}},
		"with Content-Digest changed": {"content digest is not the one of the body", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Set("Content-Digest", "sha-256=:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=:")
			return r
		}},
		"with the body changed": {"content digest is not the one of the body", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Body = io.NopCloser(strings.NewReader(`{"prompt":"another"}`))
			return r
		}},
		"with a body that cannot be read": {"body cannot be read", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Body = io.NopCloser(errorReader{})
			return r
		}},
		"with the signature changed": {"does not verify", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			value := strings.TrimSuffix(strings.TrimPrefix(r.Header.Get("Signature"), "hubloo=:"), ":")
			sig, err := base64.StdEncoding.DecodeString(value)
			require.NoError(t, err)
			sig[10] ^= 1
			r.Header.Set("Signature", "hubloo=:"+base64.StdEncoding.EncodeToString(sig)+":")
			return r
		}},
		"with a signature of 63 bytes": {"not 64 bytes in base64", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Set("Signature", "hubloo=:"+base64.StdEncoding.EncodeToString(make([]byte, 63))+":")
			return r
		}},
		"with a signature not in base64": {"not 64 bytes in base64", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Set("Signature", "hubloo=:not base64:")
			return r
		}},
		"with a signature not a byte sequence": {"not a byte sequence", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.Header.Set("Signature", `hubloo="abc"`)
			return r
		}},
		"signed by another key under a registered key id": {"does not verify", func(t *testing.T) *http.Request {
			return signedPost(t, stranger, signedtest.Params{KeyID: keyID})
		}},
		"created more than 120 s ago": {"created too far from now", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{Created: now.Add(-121 * time.Second)})
		}},
		"created more than 120 s ahead": {"created too far from now", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{Created: now.Add(121 * time.Second)})
		}},
		"with a nonce of 15 bytes": {"nonce is not 16 to 64 bytes", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{Nonce: nonceOf(15)})
		}},
		"with a nonce of 65 bytes": {"nonce is not 16 to 64 bytes", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{Nonce: nonceOf(65)})
		}},
		"with a nonce not in base64url": {"parameters of the signature are not those of the profile", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{Nonce: base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{0xfb}, 16))})
		}},
		"with a key id that is no key id": {"key id is not a key id", func(t *testing.T) *http.Request {
			return signedPost(t, f.signer, signedtest.Params{KeyID: "abc"})
		}},
		"by an unknown key": {"not registered, or revoked", func(t *testing.T) *http.Request {
			return signedPost(t, stranger, signedtest.Params{})
		}},
		"by a revoked key": {"not registered, or revoked", func(t *testing.T) *http.Request {
			return signedPost(t, revoked, signedtest.Params{})
		}},
		"over TLS with the certificate of another key": {"client certificate is not of the key that signed", func(t *testing.T) *http.Request {
			return signedtest.WithCertificate(signedPost(t, f.signer, signedtest.Params{}), stranger.Certificate(t))
		}},
		"over TLS without a client certificate": {"presents no client certificate", func(t *testing.T) *http.Request {
			r := signedPost(t, f.signer, signedtest.Params{})
			r.TLS = &tls.ConnectionState{Version: tls.VersionTLS13}
			return r
		}},
	}
	for i := range signedtest.Components {
		cases["without the component "+signedtest.Components[i]] = refused{
			"does not cover the components of the profile", func(t *testing.T) *http.Request {
				return signedPost(t, f.signer, signedtest.Params{Components: without(signedtest.Components, i)})
			},
		}
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			id, logs := f.identity(t)
			r := c.build(t)

			got, err := id.UserID(r)

			require.ErrorIs(t, err, identity.ErrUnauthenticated)
			require.ErrorContains(t, err, c.reason)
			assert.Empty(t, got)
			assert.Contains(t, logs.String(), "refuse a signed request")
			assert.Contains(t, logs.String(), c.reason)
			assertNothingSecretLogged(t, logs.String(), r)
		})
	}
}

func TestABodyLargerThan24MiBIsTooLargeBeforeAnySignatureIsChecked(t *testing.T) {
	f := setUp(t)
	large := func(t *testing.T) *http.Request {
		t.Helper()
		return httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/sessions", bytes.NewReader(make([]byte, signed.MaxBody+1)))
	}
	cases := map[string]func(t *testing.T) *http.Request{
		"signed":   func(t *testing.T) *http.Request { r := large(t); f.signer.Sign(t, r); return r },
		"unsigned": large,
		"of an unknown length": func(t *testing.T) *http.Request {
			r := large(t)
			f.signer.Sign(t, r)
			r.ContentLength = -1
			return r
		},
		"capped by the listener": func(t *testing.T) *http.Request {
			r := large(t)
			f.signer.Sign(t, r)
			r.ContentLength = -1
			r.Body = http.MaxBytesReader(httptest.NewRecorder(), r.Body, signed.MaxBody)
			return r
		},
	}
	for name, build := range cases {
		t.Run(name, func(t *testing.T) {
			id, logs := f.identity(t)

			got, err := id.UserID(build(t))

			require.ErrorIs(t, err, identity.ErrBodyTooLarge)
			require.NotErrorIs(t, err, identity.ErrUnauthenticated)
			assert.Empty(t, got)
			assert.Contains(t, logs.String(), "refuse a body too large")
		})
	}
}

func TestABodyOf24MiBIsAccepted(t *testing.T) {
	f := setUp(t)
	id, _ := f.identity(t)
	r := httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/sessions", bytes.NewReader(make([]byte, signed.MaxBody)))
	f.signer.Sign(t, r)
	r.ContentLength = -1

	got, err := id.UserID(r)

	require.NoError(t, err)
	assert.Equal(t, f.owner, got)
}

func TestASignatureIsAcceptedUpTo120SecondsFromTheClock(t *testing.T) {
	f := setUp(t)
	id, _ := f.identity(t)

	for _, created := range []time.Time{now.Add(-120 * time.Second), now.Add(120 * time.Second)} {
		got, err := id.UserID(signedPost(t, f.signer, signedtest.Params{Created: created}))

		require.NoError(t, err, created)
		assert.Equal(t, f.owner, got)
	}
}

func TestANonceIsRefusedOnceSeen(t *testing.T) {
	f := setUp(t)
	id, logs := f.identity(t)
	first := signedPost(t, f.signer, signedtest.Params{})
	replayed := retarget(t, signedPost(t, f.signer, signedtest.Params{}), "/v1/sessions?archived=true")
	replayed.Header = first.Header.Clone()
	nonce := signedNonce.FindStringSubmatch(first.Header.Get("Signature-Input"))[1]
	elsewhere := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/projects", nil)
	f.signer.SignWith(t, elsewhere, signedtest.Params{Nonce: nonce})

	_, err := id.UserID(first)
	require.NoError(t, err)
	_, replay := id.UserID(replayed)
	_, reused := id.UserID(elsewhere)

	require.ErrorIs(t, replay, identity.ErrUnauthenticated)
	require.ErrorIs(t, reused, identity.ErrUnauthenticated)
	assert.Contains(t, logs.String(), "the nonce was seen already")
	assertNothingSecretLogged(t, logs.String(), first)
}

func TestANonceIsRefusedUpToTheLastSecondItsSignatureIsAccepted(t *testing.T) {
	f := setUp(t)
	clock := now.Add(-signed.MaxSkew)
	id, _ := newIdentity(t, f.keys, theMachine(t), func() time.Time { return clock })
	first := signedPost(t, f.signer, signedtest.Params{Created: now})
	replayed := retarget(t, signedPost(t, f.signer, signedtest.Params{}), "/v1/sessions?archived=true")
	replayed.Header = first.Header.Clone()

	_, err := id.UserID(first)
	require.NoError(t, err)
	clock = now.Add(signed.MaxSkew)
	_, err = id.UserID(replayed)

	require.ErrorIs(t, err, identity.ErrUnauthenticated)
	require.ErrorContains(t, err, "the nonce was seen already")
}

func TestTheNoncesRefuseARequestWhenFull(t *testing.T) {
	f := setUp(t)
	id, logs := f.identity(t)
	signed.LimitNonces(id, 1)

	_, err := id.UserID(signedPost(t, f.signer, signedtest.Params{}))
	require.NoError(t, err)
	_, err = id.UserID(signedPost(t, f.signer, signedtest.Params{}))

	require.ErrorIs(t, err, identity.ErrUnauthenticated)
	assert.Contains(t, logs.String(), "too many signed requests")
}

func TestOverTLSTheCertificateMustHoldTheSigningKey(t *testing.T) {
	f := setUp(t)
	id, _ := f.identity(t)

	got, err := id.UserID(signedtest.WithCertificate(signedPost(t, f.signer, signedtest.Params{}), f.signer.Certificate(t)))

	require.NoError(t, err)
	assert.Equal(t, f.owner, got)
}

func TestThePathAndTheQueryAreVerifiedAsSent(t *testing.T) {
	f := setUp(t)
	id, _ := f.identity(t)
	r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/sessions/a%2Fb/items?path=%2FUsers%2Falan%20turing", nil)
	f.signer.Sign(t, r)

	got, err := id.UserID(r)

	require.NoError(t, err)
	assert.Equal(t, f.owner, got)
}

func TestARequestInAbsoluteFormIsVerifiedOnItsPath(t *testing.T) {
	f := setUp(t)
	id, _ := f.identity(t)
	r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "http://turing:7443/v1/sessions?limit=2", nil)
	f.signer.Sign(t, r)
	require.Equal(t, "http://turing:7443/v1/sessions?limit=2", r.RequestURI)

	got, err := id.UserID(r)

	require.NoError(t, err)
	assert.Equal(t, f.owner, got)
}

func TestARequestWithoutATargetIsVerifiedOnTheRoot(t *testing.T) {
	f := setUp(t)
	id, _ := f.identity(t)
	r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/", nil)
	r.URL.Path = ""
	f.signer.Sign(t, r)

	got, err := id.UserID(r)

	require.NoError(t, err)
	assert.Equal(t, f.owner, got)
}

func TestTheMachineIsReadOnce(t *testing.T) {
	f := setUp(t)
	machines := machinemocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Id: machineID}, nil).Once()
	id, _ := newIdentity(t, f.keys, machines, func() time.Time { return now })

	for range 3 {
		_, err := id.UserID(signedPost(t, f.signer, signedtest.Params{}))
		require.NoError(t, err)
	}
}

func TestAFailureOfTheServiceIsNoRefusal(t *testing.T) {
	f := setUp(t)
	disk := errors.New("disk")
	brokenMachine := machinemocks.NewMachineService(t)
	brokenMachine.EXPECT().Get(mock.Anything).Return(nil, disk)
	brokenKeys := usermocks.NewKeyRepository(t)
	brokenKeys.EXPECT().Find(mock.Anything, f.signer.KeyID(t)).Return(nil, disk)
	unreadable := usermocks.NewKeyRepository(t)
	unreadable.EXPECT().Find(mock.Anything, f.signer.KeyID(t)).
		Return(&user.Key{ID: f.signer.KeyID(t), UserID: f.owner, PublicKey: []byte("not a key")}, nil)

	for name, id := range map[string]identity.Identity{
		"the machine cannot be read": first(newIdentity(t, f.keys, brokenMachine, func() time.Time { return now })),
		"the key cannot be found":    first(newIdentity(t, brokenKeys, theMachine(t), func() time.Time { return now })),
		"the key cannot be read":     first(newIdentity(t, unreadable, theMachine(t), func() time.Time { return now })),
	} {
		got, err := id.UserID(signedPost(t, f.signer, signedtest.Params{}))

		require.Error(t, err, name)
		require.NotErrorIs(t, err, identity.ErrUnauthenticated, name)
		assert.Empty(t, got, name)
	}
}

func first(id identity.Identity, _ *lockedBuffer) identity.Identity { return id }

func TestAMachineWithoutAnIdentifierAcceptsNoRequest(t *testing.T) {
	f := setUp(t)
	nameless := machinemocks.NewMachineService(t)
	nameless.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{}, nil)
	id, _ := newIdentity(t, f.keys, nameless, func() time.Time { return now })
	signer := *f.signer
	signer.MachineID = ""

	got, err := id.UserID(signedPost(t, &signer, signedtest.Params{}))

	require.Error(t, err)
	assert.Empty(t, got)
}

// touchingKeys returns keys that find the key of f and expect it touched at each of at.
func touchingKeys(t *testing.T, f fixture, at ...time.Time) *usermocks.KeyRepository {
	t.Helper()
	key, err := f.keys.Find(t.Context(), f.signer.KeyID(t))
	require.NoError(t, err)
	keys := usermocks.NewKeyRepository(t)
	keys.EXPECT().Find(mock.Anything, key.ID).Return(key, nil)
	for _, when := range at {
		keys.EXPECT().Touch(mock.Anything, key.ID, when).Return(nil).Once()
	}
	return keys
}

func TestTheUseOfAKeyIsRecordedAtMostOnceAMinute(t *testing.T) {
	f := setUp(t)
	clock := now
	keys := touchingKeys(t, f, now, now.Add(61*time.Second))
	id, _ := newIdentity(t, keys, theMachine(t), func() time.Time { return clock })

	for _, at := range []time.Duration{0, 30 * time.Second, 61 * time.Second, 90 * time.Second} {
		clock = now.Add(at)
		signer := *f.signer
		signer.Now = func() time.Time { return clock }
		_, err := id.UserID(signedPost(t, &signer, signedtest.Params{}))
		require.NoError(t, err)
	}
}

func TestTheUseOfAKeyIsRecordedInTheRepository(t *testing.T) {
	f := setUp(t)
	lc := fxtest.NewLifecycle(t)
	id := signed.NewWithClock(lc, f.keys, theMachine(t), zerolog.Nop(), func() time.Time { return now })
	lc.RequireStart()

	_, err := id.UserID(signedPost(t, f.signer, signedtest.Params{}))
	require.NoError(t, err)
	lc.RequireStop()

	key, err := f.keys.Find(t.Context(), f.signer.KeyID(t))
	require.NoError(t, err)
	assert.True(t, now.Equal(key.LastUsedTime), key.LastUsedTime)
}

func TestAFailureToRecordTheUseOfAKeyIsLoggedAndTheRequestServed(t *testing.T) {
	f := setUp(t)
	key, err := f.keys.Find(t.Context(), f.signer.KeyID(t))
	require.NoError(t, err)
	keys := usermocks.NewKeyRepository(t)
	keys.EXPECT().Find(mock.Anything, key.ID).Return(key, nil)
	keys.EXPECT().Touch(mock.Anything, key.ID, now).Return(errors.New("disk"))
	logs := &lockedBuffer{}
	lc := fxtest.NewLifecycle(t)
	id := signed.NewWithClock(lc, keys, theMachine(t), zerolog.New(logs), func() time.Time { return now })
	lc.RequireStart()

	got, err := id.UserID(signedPost(t, f.signer, signedtest.Params{}))
	lc.RequireStop()

	require.NoError(t, err)
	assert.Equal(t, f.owner, got)
	assert.Contains(t, logs.String(), "record the use of a key")
}

func TestNoUseOfAKeyIsRecordedOnceStopped(t *testing.T) {
	f := setUp(t)
	keys := touchingKeys(t, f)
	lc := fxtest.NewLifecycle(t)
	id := signed.NewWithClock(lc, keys, theMachine(t), zerolog.Nop(), func() time.Time { return now })
	lc.RequireStart()
	lc.RequireStop()

	got, err := id.UserID(signedPost(t, f.signer, signedtest.Params{}))

	require.NoError(t, err)
	assert.Equal(t, f.owner, got)
}

func TestStopGivesUpWaitingWhenItsContextEnds(t *testing.T) {
	f := setUp(t)
	key, err := f.keys.Find(t.Context(), f.signer.KeyID(t))
	require.NoError(t, err)
	release, done := make(chan struct{}), make(chan struct{})
	keys := usermocks.NewKeyRepository(t)
	keys.EXPECT().Find(mock.Anything, key.ID).Return(key, nil)
	keys.EXPECT().Touch(mock.Anything, key.ID, now).RunAndReturn(func(context.Context, string, time.Time) error {
		defer close(done)
		<-release
		return nil
	})
	lc := fxtest.NewLifecycle(t)
	id := signed.NewWithClock(lc, keys, theMachine(t), zerolog.Nop(), func() time.Time { return now })
	lc.RequireStart()
	_, err = id.UserID(signedPost(t, f.signer, signedtest.Params{}))
	require.NoError(t, err)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	err = lc.Stop(ctx)

	require.ErrorIs(t, err, context.Canceled)
	close(release)
	<-done
}

func TestContract(t *testing.T) {
	f := setUp(t)
	request := func(t *testing.T) *http.Request { return signedPost(t, f.signer, signedtest.Params{}) }
	identitytest.Run(t,
		func(t *testing.T) identitytest.Accepting {
			id, _ := f.identity(t)
			return identitytest.Accepting{Identity: id, Request: request, User: f.owner}
		},
		func(t *testing.T) identitytest.Refusing {
			id, _ := f.identity(t)
			return identitytest.Refusing{Identity: id, Request: post}
		})
}

func TestModuleProvidesTheIdentityUnderItsNameOnly(t *testing.T) {
	f := setUp(t)
	deps := fx.Options(
		fx.Provide(func() user.KeyRepository { return f.keys }),
		fx.Provide(func() machine.MachineService { return theMachine(t) }),
		fx.Supply(zerolog.Nop()),
		signed.Module,
	)
	var named identity.Identity
	fxtest.New(t, deps, fx.Invoke(fx.Annotate(func(id identity.Identity) { named = id }, fx.ParamTags(`name:"network"`)))).
		RequireStart().RequireStop()
	unnamed := fx.New(deps, fx.NopLogger, fx.Invoke(func(identity.Identity) {}))

	require.NotNil(t, named)
	require.Error(t, unnamed.Err(), "the identity of the socket is never the signed one")
	got, err := named.UserID(signedPost(t, f.signer, signedtest.Params{Created: time.Now()}))
	require.NoError(t, err)
	assert.Equal(t, f.owner, got)
}
