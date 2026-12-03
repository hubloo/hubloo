// Package mtls is the transport of the network in mutual TLS: TLS 1.3 only, ALPN http/1.1, a
// certificate of the signing key of the service, and a certificate of a person required of every
// client but while a pairing code is pending (docs/remote.md). On both sides only the public key
// of a certificate counts.
package mtls

import (
	"context"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"errors"
	"fmt"
	"math/big"
	"net"
	"net/http"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/pairing"
	"github.com/hubloo/hubloo/internal/serverkey"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// Module provides the transport of the network listener, named network, on the network address of
// the configuration.
var Module = fx.Module("mtls", fx.Provide(fx.Annotate(
	func(cfg config.Config, server serverkey.ServerKey, keys user.KeyRepository, pairings pairing.Pairing, log zerolog.Logger) transport.Transport {
		return New(cfg.NetworkAddress, server, keys, pairings, log)
	},
	fx.ResultTags(`name:"network"`),
)))

// certificateLife is how long the certificate of the service says it serves; the app pins its key
// and reads no date.
const certificateLife = 100 * 365 * 24 * time.Hour

var (
	errNoCertificate = errors.New("the client presented no certificate")
	errKeysUnread    = errors.New("the keys of the people cannot be read")
)

type mtls struct {
	address  string
	server   serverkey.ServerKey
	keys     user.KeyRepository
	pairings pairing.Pairing
	log      zerolog.Logger
}

// New returns the transport listening on address in mutual TLS, with a certificate of the signing
// key of server. It lets in a client whose certificate holds a key of keys; while pairings has a
// code pending, any client, so that only the pairing answers one it does not know.
func New(address string, server serverkey.ServerKey, keys user.KeyRepository, pairings pairing.Pairing, log zerolog.Logger) transport.Transport {
	return &mtls{address: address, server: server, keys: keys, pairings: pairings, log: log}
}

func (m *mtls) Address() string {
	return "mtls:" + m.address
}

// Listen makes the certificate of the service and listens on the address in TLS.
func (m *mtls) Listen(ctx context.Context) (net.Listener, error) {
	cert, err := m.certificate(ctx)
	if err != nil {
		return nil, err
	}
	ln, err := (&net.ListenConfig{}).Listen(ctx, "tcp", m.address)
	if err != nil {
		return nil, fmt.Errorf("listen on %s: %w", m.address, err)
	}
	return tls.NewListener(ln, m.config(cert)), nil
}

// certificate makes a self-signed certificate of the signing key of the service.
func (m *mtls) certificate(ctx context.Context) (tls.Certificate, error) {
	signer, err := m.server.Signer(ctx)
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("read the signing key of the service: %w", err)
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 127))
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("make the serial of the certificate: %w", err)
	}
	now := time.Now()
	template := &x509.Certificate{
		SerialNumber: serial,
		Subject:      pkix.Name{CommonName: "hubloo"},
		NotBefore:    now.Add(-time.Hour),
		NotAfter:     now.Add(certificateLife),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, signer.Public(), signer)
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("make the certificate of the service: %w", err)
	}
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: signer}, nil
}

// config is the TLS configuration of the listener. Each handshake, a resumed one included, checks
// the client against the keys with the context of its connection.
func (m *mtls) config(cert tls.Certificate) *tls.Config {
	base := &tls.Config{
		MinVersion:   tls.VersionTLS13,
		NextProtos:   []string{"http/1.1"},
		Certificates: []tls.Certificate{cert},
		// The certificates of the people are their own, signed by no authority: the handshake asks
		// for one and VerifyConnection reads its key alone.
		ClientAuth: tls.RequestClientCert,
	}
	outer := base.Clone()
	outer.GetConfigForClient = func(hello *tls.ClientHelloInfo) (*tls.Config, error) {
		conf := base.Clone()
		ctx := hello.Context()
		conf.VerifyConnection = func(cs tls.ConnectionState) error { return m.admit(ctx, cs) }
		return conf, nil
	}
	return outer
}

// admit lets in a client whose certificate holds a key of a person, and any client while a code
// is pending.
func (m *mtls) admit(ctx context.Context, cs tls.ConnectionState) error {
	err := m.known(ctx, cs.PeerCertificates)
	if err == nil || m.pairings.Pending() {
		return nil
	}
	// Anyone on the network may knock, with no certificate or one of any key: only keys that
	// cannot be read say something of the service.
	event := m.log.Debug()
	if errors.Is(err, errKeysUnread) {
		event = m.log.Warn()
	}
	event.Err(err).Msg("refuse a client")
	return err
}

// known checks that the key of the first certificate of certs is a registered key, not revoked.
func (m *mtls) known(ctx context.Context, certs []*x509.Certificate) error {
	if len(certs) == 0 {
		return errNoCertificate
	}
	keyID, err := p256.KeyID(certs[0].RawSubjectPublicKeyInfo)
	if err != nil {
		return fmt.Errorf("read the key of the client certificate: %w", err)
	}
	_, err = m.keys.Find(ctx, keyID)
	switch {
	case errors.Is(err, user.ErrKeyNotFound):
		return fmt.Errorf("the key of the client certificate: %w", err)
	case err != nil:
		return fmt.Errorf("%w: %w", errKeysUnread, err)
	}
	return nil
}

// Peer tells the address of the client and the key of its certificate, which the handshake
// checked; none for a client let in without one while a code is pending.
func (m *mtls) Peer(r *http.Request) transport.Peer {
	peer := transport.Peer{Address: r.RemoteAddr, Certified: true}
	if host, _, err := net.SplitHostPort(r.RemoteAddr); err == nil {
		peer.Address = host
	}
	if r.TLS != nil && len(r.TLS.PeerCertificates) > 0 {
		peer.Key = r.TLS.PeerCertificates[0].RawSubjectPublicKeyInfo
	}
	return peer
}
