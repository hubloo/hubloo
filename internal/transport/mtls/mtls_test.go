package mtls_test

import (
	"bytes"
	"context"
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"errors"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/pairing"
	pairingmocks "github.com/hubloo/hubloo/internal/pairing/mocks"
	"github.com/hubloo/hubloo/internal/serverkey"
	serverkeymocks "github.com/hubloo/hubloo/internal/serverkey/mocks"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/transport/mtls"
	"github.com/hubloo/hubloo/internal/transport/transporttest"
	"github.com/hubloo/hubloo/internal/user"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// service is an mtls transport and what it reads: the signing key, the registered keys and
// whether a code is pending.
type service struct {
	transport transport.Transport
	signing   *ecdsa.PrivateKey
	// registered are the key ids Find answers; a disk error when broken.
	registered keySet
	broken     atomic.Bool
	pending    atomic.Bool
	logs       *logBuffer
}

// logBuffer holds the logs the handshakes write while the test reads them.
type logBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *logBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p) //nolint:wrapcheck // a buffer
}

func (b *logBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

// keySet is a set of key ids the handshakes read while a test changes it.
type keySet struct {
	mu  sync.Mutex
	ids map[string]bool
}

func (k *keySet) add(id string) {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.ids == nil {
		k.ids = map[string]bool{}
	}
	k.ids[id] = true
}

func (k *keySet) remove(id string) {
	k.mu.Lock()
	defer k.mu.Unlock()
	delete(k.ids, id)
}

func (k *keySet) has(id string) bool {
	k.mu.Lock()
	defer k.mu.Unlock()
	return k.ids[id]
}

func newKey(t *testing.T, curve elliptic.Curve) *ecdsa.PrivateKey {
	t.Helper()
	key, err := ecdsa.GenerateKey(curve, rand.Reader)
	require.NoError(t, err)
	return key
}

func keyID(t *testing.T, key *ecdsa.PrivateKey) string {
	t.Helper()
	der, err := p256.MarshalPublicKey(&key.PublicKey)
	require.NoError(t, err)
	id, err := p256.KeyID(der)
	require.NoError(t, err)
	return id
}

func newService(t *testing.T) *service {
	t.Helper()
	s := &service{signing: newKey(t, elliptic.P256()), logs: &logBuffer{}}
	server := serverkeymocks.NewServerKey(t)
	server.EXPECT().Signer(mock.Anything).Return(s.signing, nil).Maybe()
	keys := usermocks.NewKeyRepository(t)
	keys.EXPECT().Find(mock.Anything, mock.Anything).RunAndReturn(func(_ context.Context, id string) (*user.Key, error) {
		if s.broken.Load() {
			return nil, errors.New("disk")
		}
		if s.registered.has(id) {
			return &user.Key{ID: id, UserID: "usr_01"}, nil
		}
		return nil, user.ErrKeyNotFound
	}).Maybe()
	pairings := pairingmocks.NewPairing(t)
	pairings.EXPECT().Pending().RunAndReturn(s.pending.Load).Maybe()
	s.transport = mtls.New("127.0.0.1:0", server, keys, pairings, zerolog.New(s.logs))
	return s
}

// certificate is a client certificate of key, signed by signer, valid from notBefore for a day.
func certificate(t *testing.T, key *ecdsa.PrivateKey, signer crypto.Signer, notBefore time.Time) tls.Certificate {
	t.Helper()
	template := &x509.Certificate{
		SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "MacBook"},
		NotBefore: notBefore, NotAfter: notBefore.Add(24 * time.Hour),
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, signer)
	require.NoError(t, err)
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}
}

// selfSigned is a client certificate of key, signed by key.
func selfSigned(t *testing.T, key *ecdsa.PrivateKey) *tls.Certificate {
	t.Helper()
	cert := certificate(t, key, key, time.Now().Add(-time.Hour))
	return &cert
}

// client returns a client of the service presenting cert (none when nil), which checks the
// service holds its signing key, as the app pins it.
func (s *service) client(t *testing.T, cert *tls.Certificate, tune ...func(*tls.Config)) *http.Client {
	t.Helper()
	want, err := p256.MarshalPublicKey(&s.signing.PublicKey)
	require.NoError(t, err)
	conf := &tls.Config{
		InsecureSkipVerify: true, //nolint:gosec // the key of the service is checked below
		NextProtos:         []string{"http/1.1"},
		VerifyConnection: func(cs tls.ConnectionState) error {
			if !bytes.Equal(cs.PeerCertificates[0].RawSubjectPublicKeyInfo, want) {
				return errors.New("not the key of the service")
			}
			return nil
		},
	}
	if cert != nil {
		conf.Certificates = []tls.Certificate{*cert}
	}
	for _, f := range tune {
		f(conf)
	}
	return &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{TLSClientConfig: conf, DisableKeepAlives: true}}
}

// serve listens and serves an answer that tells the peer, and returns the root URL.
func (s *service) serve(t *testing.T) (string, <-chan transport.Peer) {
	t.Helper()
	ln, err := s.transport.Listen(t.Context())
	require.NoError(t, err)
	peers := make(chan transport.Peer, 16)
	srv := &http.Server{ReadHeaderTimeout: 5 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		peers <- s.transport.Peer(r)
		_, _ = io.WriteString(w, r.Proto)
	})}
	go func() { _ = srv.Serve(ln) }()
	t.Cleanup(func() { _ = srv.Close() })
	return "https://" + ln.Addr().String(), peers
}

func get(t *testing.T, client *http.Client, url string) (*http.Response, error) {
	t.Helper()
	req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, url+"/v1/health", nil)
	require.NoError(t, err)
	resp, err := client.Do(req)
	if err == nil {
		t.Cleanup(func() { _ = resp.Body.Close() })
	}
	return resp, err //nolint:wrapcheck // the test reads it as it is
}

func TestContract(t *testing.T) {
	transporttest.Run(t, func(t *testing.T) transporttest.Subject {
		s := newService(t)
		person := newKey(t, elliptic.P256())
		s.registered.add(keyID(t, person))
		return transporttest.Subject{
			Transport: s.transport,
			Client: func(t *testing.T, ln net.Listener) (*http.Client, string) {
				return s.client(t, selfSigned(t, person)), "https://" + ln.Addr().String()
			},
		}
	})
}

func TestLetsInTheKeyOfAPersonAndTellsIt(t *testing.T) {
	s := newService(t)
	person := newKey(t, elliptic.P256())
	s.registered.add(keyID(t, person))
	url, peers := s.serve(t)

	resp, err := get(t, s.client(t, selfSigned(t, person)), url)

	require.NoError(t, err)
	assert.Equal(t, http.StatusOK, resp.StatusCode)
	assert.Equal(t, "HTTP/1.1", resp.Proto)
	assert.Equal(t, "http/1.1", resp.TLS.NegotiatedProtocol)
	assert.Equal(t, uint16(tls.VersionTLS13), resp.TLS.Version)
	peer := <-peers
	der, err := p256.MarshalPublicKey(&person.PublicKey)
	require.NoError(t, err)
	assert.Equal(t, transport.Peer{Address: "127.0.0.1", Certified: true, Key: der}, peer)
}

func TestOnlyTheKeyOfACertificateCounts(t *testing.T) {
	s := newService(t)
	person := newKey(t, elliptic.P256())
	s.registered.add(keyID(t, person))
	url, _ := s.serve(t)
	// Expired, signed by another key, named anything: its key alone is read.
	odd := certificate(t, person, newKey(t, elliptic.P256()), time.Now().Add(-48*time.Hour))

	resp, err := get(t, s.client(t, &odd), url)

	require.NoError(t, err)
	assert.Equal(t, http.StatusOK, resp.StatusCode)
}

func TestRefusesAClientWithoutAKeyOfAPerson(t *testing.T) {
	s := newService(t)
	revoked := newKey(t, elliptic.P256())
	url, peers := s.serve(t)
	p384 := newKey(t, elliptic.P384())

	for name, cert := range map[string]*tls.Certificate{
		"no certificate": nil,
		"unknown key":    selfSigned(t, newKey(t, elliptic.P256())),
		"revoked key":    selfSigned(t, revoked),
		"not P-256":      selfSigned(t, p384),
	} {
		_, err := get(t, s.client(t, cert), url)

		require.Error(t, err, name)
	}
	assert.Empty(t, peers, "no request reached the handler")
	assert.Eventually(t, func() bool { return strings.Contains(s.logs.String(), "refuse a client") }, 5*time.Second, 10*time.Millisecond)
	assert.NotContains(t, s.logs.String(), `"level":"warn"`, "a stranger is no news")
}

func TestRefusesEveryClientWhenTheKeysCannotBeRead(t *testing.T) {
	s := newService(t)
	person := newKey(t, elliptic.P256())
	s.registered.add(keyID(t, person))
	s.broken.Store(true)
	url, _ := s.serve(t)

	_, err := get(t, s.client(t, selfSigned(t, person)), url)

	require.Error(t, err)
	assert.Eventually(t, func() bool { return strings.Contains(s.logs.String(), `"level":"warn"`) }, 5*time.Second, 10*time.Millisecond,
		"keys that cannot be read are worth a warning")
}

func TestLetsAnyClientInWhileACodeIsPending(t *testing.T) {
	s := newService(t)
	s.pending.Store(true)
	url, peers := s.serve(t)
	unknown := newKey(t, elliptic.P256())

	none, err := get(t, s.client(t, nil), url)
	require.NoError(t, err)
	stranger, err := get(t, s.client(t, selfSigned(t, unknown)), url)
	require.NoError(t, err)

	assert.Equal(t, http.StatusOK, none.StatusCode)
	assert.Equal(t, http.StatusOK, stranger.StatusCode)
	assert.Equal(t, transport.Peer{Address: "127.0.0.1", Certified: true}, <-peers, "certified, with no key")
	der, err := p256.MarshalPublicKey(&unknown.PublicKey)
	require.NoError(t, err)
	assert.Equal(t, der, (<-peers).Key)
	s.pending.Store(false)
	_, err = get(t, s.client(t, nil), url)
	require.Error(t, err, "once no code is pending")
}

func TestChecksAResumedSessionAgain(t *testing.T) {
	s := newService(t)
	person := newKey(t, elliptic.P256())
	id := keyID(t, person)
	s.registered.add(id)
	url, _ := s.serve(t)
	cache := tls.NewLRUClientSessionCache(4)
	client := s.client(t, selfSigned(t, person), func(c *tls.Config) { c.ClientSessionCache = cache })
	first, err := get(t, client, url)
	require.NoError(t, err)
	_, _ = io.ReadAll(first.Body)
	resumed, err := get(t, client, url)
	require.NoError(t, err)
	require.True(t, resumed.TLS.DidResume, "the client resumes its session")
	_, _ = io.ReadAll(resumed.Body)

	s.registered.remove(id)
	_, err = get(t, client, url)

	require.Error(t, err, "a key revoked since is refused on a resumed session too")
}

func TestServesTLS13AndHTTP11Only(t *testing.T) {
	s := newService(t)
	person := newKey(t, elliptic.P256())
	s.registered.add(keyID(t, person))
	url, _ := s.serve(t)

	_, tls12 := get(t, s.client(t, selfSigned(t, person), func(c *tls.Config) { c.MaxVersion = tls.VersionTLS12 }), url)
	_, h2 := get(t, s.client(t, selfSigned(t, person), func(c *tls.Config) { c.NextProtos = []string{"h2"} }), url)

	require.Error(t, tls12)
	require.Error(t, h2)
}

func TestListenFailsWithoutTheKeyOfTheServiceOrTheAddress(t *testing.T) {
	server := serverkeymocks.NewServerKey(t)
	server.EXPECT().Signer(mock.Anything).Return(nil, errors.New("locked")).Once()

	_, err := mtls.New("127.0.0.1:0", server, usermocks.NewKeyRepository(t), pairingmocks.NewPairing(t), zerolog.Nop()).Listen(t.Context())
	require.ErrorContains(t, err, "signing key of the service")

	taken, err := (&net.ListenConfig{}).Listen(t.Context(), "tcp", "127.0.0.1:0")
	require.NoError(t, err)
	t.Cleanup(func() { _ = taken.Close() })
	server.EXPECT().Signer(mock.Anything).Return(newKey(t, elliptic.P256()), nil).Once()
	_, err = mtls.New(taken.Addr().String(), server, usermocks.NewKeyRepository(t), pairingmocks.NewPairing(t), zerolog.Nop()).Listen(t.Context())
	require.ErrorContains(t, err, "listen on")

	server.EXPECT().Signer(mock.Anything).Return(rsaLike{}, nil).Once()
	_, err = mtls.New("127.0.0.1:0", server, usermocks.NewKeyRepository(t), pairingmocks.NewPairing(t), zerolog.Nop()).Listen(t.Context())
	require.ErrorContains(t, err, "make the certificate of the service")
}

// rsaLike is a signer x509 cannot make a certificate with.
type rsaLike struct{}

func (rsaLike) Public() crypto.PublicKey { return "not a key" }
func (rsaLike) Sign(io.Reader, []byte, crypto.SignerOpts) ([]byte, error) {
	return nil, errors.New("cannot sign")
}

func TestPeerWithoutTLSTellsTheAddressAlone(t *testing.T) {
	tr := mtls.New(":7443", serverkeymocks.NewServerKey(t), usermocks.NewKeyRepository(t), pairingmocks.NewPairing(t), zerolog.Nop())
	r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/", nil)
	r.RemoteAddr = "not an address"

	assert.Equal(t, transport.Peer{Address: "not an address", Certified: true}, tr.Peer(r))
	assert.Equal(t, "mtls::7443", tr.Address())
}

func TestModuleProvidesTheNetworkTransport(t *testing.T) {
	var tr transport.Transport
	fxtest.New(t,
		fx.Supply(config.Config{NetworkAddress: "127.0.0.1:7443"}, zerolog.Nop()),
		fx.Supply(fx.Annotate(serverkeymocks.NewServerKey(t), fx.As(new(serverkey.ServerKey)))),
		fx.Supply(fx.Annotate(usermocks.NewKeyRepository(t), fx.As(new(user.KeyRepository)))),
		fx.Supply(fx.Annotate(pairingmocks.NewPairing(t), fx.As(new(pairing.Pairing)))),
		mtls.Module,
		fx.Invoke(fx.Annotate(func(t transport.Transport) { tr = t }, fx.ParamTags(`name:"network"`))),
	).RequireStart().RequireStop()

	assert.Equal(t, "mtls:127.0.0.1:7443", tr.Address())
}
