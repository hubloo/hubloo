package doctor

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"net"
	"strings"
	"time"

	"github.com/hubloo/hubloo/internal/install"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// networkChecks reads the network of the installation, and returns its check, then the checks of
// its port and of what stands in front of it: the certificate in mtls, cloudflared in cloudflare.
func (d *doctor) networkChecks(ctx context.Context) []check {
	readCtx, cancel := context.WithTimeout(ctx, checkTimeout)
	network, err := d.installation.Installed(readCtx)
	cancel()
	checks := []check{{"network", func(context.Context) result { return networkResult(network, err) }}}
	if err != nil || network.Off() || network.Validate() != nil {
		return checks
	}
	address := dialAddress(network)
	// Whether the port answered, which the certificate needs.
	listens := false
	checks = append(checks, check{"port", func(ctx context.Context) result {
		res := checkPort(ctx, address)
		listens = res.ok
		return res
	}})
	switch network.Mode {
	case install.ModeMTLS:
		checks = append(checks, check{"cert", func(ctx context.Context) result {
			if !listens {
				return result{skipped: true, detail: "not checked without the port"}
			}
			return checkCertificate(ctx, address, time.Now())
		}})
	case install.ModeCloudflare:
		checks = append(checks, check{"tunnel", d.checkTunnel})
	case install.ModeOff:
	}
	return checks
}

func networkResult(network install.Network, err error) result {
	switch {
	case errors.Is(err, install.ErrNotInstalled):
		return passed("off: no service of hubloo install here, and the service of the app opens no network port")
	case err != nil:
		return failed("cannot be read: %v", err)
	}
	if err := network.Validate(); err != nil {
		return failed("the job %s holds a network the service refuses: %v", install.Label, err)
	}
	return passed("%s (job %s)", network, install.Label)
}

// dialAddress is where the doctor reaches the listener of network from this machine: the address
// it listens on, the loopback for one that listens on every interface, and always the loopback
// behind cloudflared.
func dialAddress(network install.Network) string {
	address := network.ListenAddress()
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return address
	}
	ip := net.ParseIP(host)
	switch {
	case network.Mode == install.ModeCloudflare, host == "", ip != nil && ip.To4() != nil && ip.IsUnspecified():
		host = "127.0.0.1"
	case ip != nil && ip.IsUnspecified():
		host = "::1"
	}
	return net.JoinHostPort(host, port)
}

func checkPort(ctx context.Context, address string) result {
	conn, err := (&net.Dialer{}).DialContext(ctx, "tcp", address)
	if err != nil {
		return failed("nothing listens on %s: %v", address, err)
	}
	_ = conn.Close()
	return passed("listens on %s", address)
}

// checkCertificate reads the certificate the listener at address presents, without a certificate
// of its own: TLS 1.3 sends the certificate of the service before it asks for the client's.
func checkCertificate(ctx context.Context, address string, now time.Time) result {
	var cert *x509.Certificate
	dialer := tls.Dialer{Config: &tls.Config{
		// The certificate is self-signed: the apps pin its key, and the doctor only reads it.
		InsecureSkipVerify: true, //nolint:gosec // read, never trusted
		MinVersion:         tls.VersionTLS13,
		NextProtos:         []string{"http/1.1"},
		VerifyConnection: func(state tls.ConnectionState) error {
			if len(state.PeerCertificates) > 0 {
				cert = state.PeerCertificates[0]
			}
			return nil
		},
	}}
	conn, err := dialer.DialContext(ctx, "tcp", address)
	if conn != nil {
		_ = conn.Close()
	}
	if cert == nil {
		return failed("no TLS 1.3 certificate on %s: %v", address, err)
	}
	keyID, err := p256.KeyID(cert.RawSubjectPublicKeyInfo)
	if err != nil {
		return failed("the certificate on %s holds no P-256 key: %v", address, err)
	}
	if now.After(cert.NotAfter) {
		return failed("the certificate on %s, key %s, expired on %s", address, keyID, cert.NotAfter.Format(time.DateOnly))
	}
	return passed("TLS 1.3, key %s, valid until %s", keyID, cert.NotAfter.Format(time.DateOnly))
}

// checkTunnel looks for the cloudflared that brings the requests of Cloudflare to the listener.
func (d *doctor) checkTunnel(ctx context.Context) result {
	// pgrep fails when it finds nothing.
	out, _ := d.sys.Output(ctx, "pgrep", "-x", "cloudflared")
	pids := strings.Fields(string(out))
	if len(pids) == 0 {
		return failed("cloudflared does not run, so Cloudflare cannot reach the service")
	}
	return passed("cloudflared runs (pid %s)", strings.Join(pids, ", "))
}
