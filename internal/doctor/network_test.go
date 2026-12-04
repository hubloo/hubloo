package doctor_test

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
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/doctor"
	"github.com/hubloo/hubloo/internal/install"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// installed is a machine where hubloo install installed the service with network, or err.
type installed struct {
	network install.Network
	err     error
}

func (i installed) Installed(context.Context) (install.Network, error) { return i.network, i.err }

// tunnel is a logged in machine where pgrep -x cloudflared prints pids.
type tunnel struct {
	claudeAuth
	pids string
}

func (t tunnel) Output(ctx context.Context, path string, args ...string) ([]byte, error) {
	if path == "pgrep" {
		if strings.Join(args, " ") != "-x cloudflared" {
			return nil, errors.New("unexpected command")
		}
		if t.pids == "" {
			return nil, errors.New("exit status 1")
		}
		return []byte(t.pids), nil
	}
	return t.claudeAuth.Output(ctx, path, args...)
}

// run runs the doctor of a healthy machine whose service hubloo install installed so, and
// returns its report.
func run(t *testing.T, installation doctor.Installation, sys tunnel) (string, error) {
	t.Helper()
	d := doctor.NewDoctor(config.Config{DataDir: privateDir(t)}, probe{},
		checkerSaying(t, healthyClaude, nil), runnerSaying(t, healthyRunner, nil), sys, installation, noWorksites{})
	var out bytes.Buffer
	err := d.Run(t.Context(), &out)
	return out.String(), err
}

// certificate is a self-signed certificate of a key of curve, valid until notAfter.
func certificate(t *testing.T, curve elliptic.Curve, notAfter time.Time) tls.Certificate {
	t.Helper()
	key, err := ecdsa.GenerateKey(curve, rand.Reader)
	require.NoError(t, err)
	template := &x509.Certificate{
		SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "hubloo"},
		NotBefore: time.Now().Add(-48 * time.Hour), NotAfter: notAfter,
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, key.Public(), key)
	require.NoError(t, err)
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: crypto.Signer(key)}
}

// listener serves TLS with cert, asking for a certificate of the client as mtls does, and returns
// its address.
func listener(t *testing.T, cert tls.Certificate, maxVersion uint16) string {
	t.Helper()
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	srv.TLS = &tls.Config{
		Certificates: []tls.Certificate{cert}, ClientAuth: tls.RequireAnyClientCert, MaxVersion: maxVersion,
		MinVersion: tls.VersionTLS12,
	}
	srv.StartTLS()
	t.Cleanup(srv.Close)
	return srv.Listener.Addr().String()
}

// closedPort is an address of the loopback nothing listens on.
func closedPort(t *testing.T) string {
	t.Helper()
	ln, err := (&net.ListenConfig{}).Listen(t.Context(), "tcp", "127.0.0.1:0")
	require.NoError(t, err)
	address := ln.Addr().String()
	require.NoError(t, ln.Close())
	return address
}

func TestDoctorChecksTheListenerOfMTLS(t *testing.T) {
	notAfter := time.Now().Add(365 * 24 * time.Hour)
	cert := certificate(t, elliptic.P256(), notAfter)
	address := listener(t, cert, 0)
	leaf, err := x509.ParseCertificate(cert.Certificate[0])
	require.NoError(t, err)
	keyID, err := p256.KeyID(leaf.RawSubjectPublicKeyInfo)
	require.NoError(t, err)
	_, port, err := net.SplitHostPort(address)
	require.NoError(t, err)
	network := install.Network{Mode: install.ModeMTLS, Address: ":" + port, PublicURL: "https://100.96.140.41:" + port}

	out, err := run(t, installed{network: network}, tunnel{claudeAuth: loggedIn})

	require.NoError(t, err)
	assert.Contains(t, out, "✓ network  mtls on :"+port+", reached at https://100.96.140.41:"+port+" (job com.hubloo.service)\n")
	assert.Contains(t, out, "✓ port     listens on "+address+"\n")
	assert.Contains(t, out, "✓ cert     TLS 1.3, key "+keyID+", valid until "+notAfter.UTC().Format(time.DateOnly)+"\n")
}

func TestDoctorFailsOnACertificateTheAppsWouldRefuse(t *testing.T) {
	for name, tc := range map[string]struct {
		cert       tls.Certificate
		maxVersion uint16
		want       string
	}{
		"expired": {
			cert: certificate(t, elliptic.P256(), time.Now().Add(-24*time.Hour)),
			want: "expired on",
		},
		"another curve": {
			cert: certificate(t, elliptic.P384(), time.Now().Add(time.Hour)),
			want: "holds no P-256 key",
		},
		"TLS 1.2": {
			cert: certificate(t, elliptic.P256(), time.Now().Add(time.Hour)), maxVersion: tls.VersionTLS12,
			want: "no TLS 1.3 certificate on",
		},
	} {
		t.Run(name, func(t *testing.T) {
			address := listener(t, tc.cert, tc.maxVersion)

			out, err := run(t, installed{network: install.Network{Mode: install.ModeMTLS, Address: address}},
				tunnel{claudeAuth: loggedIn})

			require.ErrorIs(t, err, doctor.ErrChecksFailed)
			assert.Contains(t, err.Error(), "1 of 8 checks failed")
			assert.Contains(t, out, "✗ cert     ")
			assert.Contains(t, out, tc.want)
		})
	}
}

func TestDoctorFailsOnAPortNothingListensOn(t *testing.T) {
	address := closedPort(t)

	out, err := run(t, installed{network: install.Network{Mode: install.ModeMTLS, Address: address}},
		tunnel{claudeAuth: loggedIn})

	require.ErrorIs(t, err, doctor.ErrChecksFailed)
	assert.Contains(t, out, "✗ port     nothing listens on "+address)
	assert.Contains(t, out, "- cert     not checked without the port\n")
	assert.Contains(t, out, "no public URL: hubloo pair makes no code until --public-url gives one")
}

func TestDoctorChecksCloudflaredBehindCloudflare(t *testing.T) {
	ln, err := (&net.ListenConfig{}).Listen(t.Context(), "tcp", "127.0.0.1:0")
	require.NoError(t, err)
	t.Cleanup(func() { _ = ln.Close() })
	_, port, err := net.SplitHostPort(ln.Addr().String())
	require.NoError(t, err)
	network := install.Network{Mode: install.ModeCloudflare, Address: ":" + port, PublicURL: "https://hubloo.example.com"}

	out, err := run(t, installed{network: network}, tunnel{claudeAuth: loggedIn, pids: "812\n913\n"})

	require.NoError(t, err)
	assert.Contains(t, out, "✓ port     listens on 127.0.0.1:"+port+"\n")
	assert.Contains(t, out, "✓ tunnel   cloudflared runs (pid 812, 913)\n")
	assert.NotContains(t, out, "cert")

	out, err = run(t, installed{network: network}, tunnel{claudeAuth: loggedIn})

	require.ErrorIs(t, err, doctor.ErrChecksFailed)
	assert.Contains(t, out, "✗ tunnel   cloudflared does not run, so Cloudflare cannot reach the service\n")
}

func TestDoctorReportsTheNetworkOfTheInstallation(t *testing.T) {
	for name, tc := range map[string]struct {
		installation installed
		ok           bool
		want         string
	}{
		"off": {
			installation: installed{network: install.Network{Mode: install.ModeOff}}, ok: true,
			want: "✓ network  off: the service listens on its socket only (job com.hubloo.service)\n",
		},
		"unreadable": {
			installation: installed{err: errors.New("malformed definition")},
			want:         "✗ network  cannot be read: malformed definition\n",
		},
		"refused": {
			installation: installed{network: install.Network{Mode: "tailscale"}},
			want:         "✗ network  the job com.hubloo.service holds a network the service refuses",
		},
	} {
		t.Run(name, func(t *testing.T) {
			out, err := run(t, tc.installation, tunnel{claudeAuth: loggedIn})

			if tc.ok {
				require.NoError(t, err)
			} else {
				require.ErrorIs(t, err, doctor.ErrChecksFailed)
			}
			assert.Contains(t, out, tc.want)
			assert.NotContains(t, out, "port     ", "no check of the port")
		})
	}
}

func TestDialAddressReachesTheListenerFromThisMachine(t *testing.T) {
	for address, want := range map[string]string{
		"":                   "127.0.0.1:7443",
		":7443":              "127.0.0.1:7443",
		"0.0.0.0:7443":       "127.0.0.1:7443",
		"[::]:7443":          "[::1]:7443",
		"100.96.140.41:7443": "100.96.140.41:7443",
		"[fd7a::1]:7443":     "[fd7a::1]:7443",
		"no port":            "no port",
	} {
		assert.Equal(t, want, doctor.DialAddress(install.Network{Mode: install.ModeMTLS, Address: address}), address)
	}
	assert.Equal(t, "127.0.0.1:8080",
		doctor.DialAddress(install.Network{Mode: install.ModeCloudflare, Address: "100.96.140.41:8080"}))
}
