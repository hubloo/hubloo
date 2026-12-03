// Package signed is the identity of the network listener: a request acts for the person whose key
// signed it, a signature of HTTP messages (RFC 9421) under the profile of docs/remote.md.
package signed

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// Name is the name the signed Identity is provided under, so that it never takes the place of the
// local identity of the Unix socket.
const Name = "network"

// Module provides the signed Identity under the name network.
var Module = fx.Module("signed", fx.Provide(fx.Annotate(New, fx.ResultTags(`name:"`+Name+`"`))))

const (
	// MachineHeader names the machine a request is meant for.
	MachineHeader = "Hubloo-Machine"
	// MaxSkew is how far the creation of a signature may stand from the clock of the service,
	// either way.
	MaxSkew = 120 * time.Second
	// NonceWindow is how long a nonce seen is refused: a signature is accepted for MaxSkew on either
	// side of its creation.
	NonceWindow = 2 * MaxSkew
	// MaxBody bounds the body of a request, which is read whole to check its digest: 24 MiB, the
	// largest body a route takes (a message of the user with its images) and the cap of the
	// network listener.
	MaxBody = 24 << 20
	// touchEvery is how often the use of a key is recorded at most.
	touchEvery = time.Minute
	// touchTimeout bounds the record of the use of a key.
	touchTimeout = 10 * time.Second
	// maxNonces bounds the nonces kept: a few hundred signed requests a second over the window.
	maxNonces = 1 << 16
)

type signed struct {
	keys     user.KeyRepository
	machines machine.MachineService
	log      zerolog.Logger
	now      func() time.Time
	nonces   *nonces

	// machineMu guards machine, the identifier of this machine once read.
	machineMu sync.Mutex
	machine   string

	// mu guards the record of the uses of the keys.
	mu      sync.Mutex
	touched map[string]time.Time
	stopped bool
	touches sync.WaitGroup
}

// New returns the Identity of the network listener: a request acts for the person whose registered
// key signed it, for this machine, within the last minutes, never twice. A request is resolved once:
// UserID uses up its nonce, so a second call refuses it as replayed, and replaces its body with the
// one it read, for the handler of that same request. The uses of the keys are recorded in the
// background, and awaited when lc stops.
func New(lc fx.Lifecycle, keys user.KeyRepository, machines machine.MachineService, log zerolog.Logger) identity.Identity {
	return NewWithClock(lc, keys, machines, log, time.Now)
}

// NewWithClock is New telling the time with now.
func NewWithClock(
	lc fx.Lifecycle, keys user.KeyRepository, machines machine.MachineService, log zerolog.Logger, now func() time.Time,
) identity.Identity {
	s := &signed{
		keys: keys, machines: machines, log: log.With().Str("component", "identity.signed").Logger(), now: now,
		nonces: newNonces(NonceWindow, maxNonces), touched: map[string]time.Time{},
	}
	lc.Append(fx.StopHook(s.stop))
	return s
}

// ErrBodyTooLarge is returned, rather than a refusal, for a body larger than MaxBody: the network
// listener answers it 413 PAYLOAD_TOO_LARGE, before any signature is checked.
var ErrBodyTooLarge = errors.New("PAYLOAD_TOO_LARGE")

// errNoMachineID is returned when the machine has no identifier to check Hubloo-Machine against.
var errNoMachineID = errors.New("the machine has no identifier")

// refusedError is why a request is refused, said in the logs and wrapped in
// identity.ErrUnauthenticated.
type refusedError string

// UserID resolves r once: it reads the body of r and puts it back, and uses up the nonce of r, so
// that a second call on r refuses it as replayed.
func (s *signed) UserID(r *http.Request) (string, error) {
	userID, keyID, err := s.verify(r)
	var why refusedError
	if errors.As(err, &why) {
		event := s.log.Warn().Str("reason", string(why)).Str("method", r.Method).Str("path", r.URL.Path)
		if keyID != "" {
			event = event.Str("key_id", keyID)
		}
		event.Msg("refuse a signed request")
		return "", fmt.Errorf("%w: %w", identity.ErrUnauthenticated, why)
	}
	if errors.Is(err, ErrBodyTooLarge) {
		s.log.Warn().Str("method", r.Method).Str("path", r.URL.Path).Msg("refuse a body too large")
	}
	return userID, err
}

func (r refusedError) Error() string { return string(r) }

// verify returns the user of r and the key id it names once parsed, a refusedError when r is not
// signed as it must be, or another error when the service fails to tell.
func (s *signed) verify(r *http.Request) (userID, keyID string, err error) {
	// The wall clock alone, as created is: the window of the nonces must match the one of created.
	now := s.now().Round(0)
	digest, err := bodyDigest(r)
	if err != nil {
		return "", "", err
	}
	sig, err := parseSignature(r.Header)
	if err != nil {
		return "", "", err
	}
	if skew := now.Sub(time.Unix(sig.created, 0)); skew > MaxSkew || skew < -MaxSkew {
		return "", sig.keyID, refusedError("the signature was created too far from now")
	}
	machineID, err := s.machineID(r.Context())
	if err != nil {
		return "", sig.keyID, err
	}
	if header(r.Header, MachineHeader) != machineID {
		return "", sig.keyID, refusedError("the request is meant for another machine")
	}
	if header(r.Header, "Content-Digest") != digest {
		return "", sig.keyID, refusedError("the content digest is not the one of the body")
	}
	key, err := s.keys.Find(r.Context(), sig.keyID)
	if errors.Is(err, user.ErrKeyNotFound) {
		return "", sig.keyID, refusedError("the key is not registered, or revoked")
	}
	if err != nil {
		return "", sig.keyID, fmt.Errorf("find the key of a signed request: %w", err)
	}
	if err := clientCertificate(r, sig.keyID); err != nil {
		return "", sig.keyID, err
	}
	public, err := p256.ParsePublicKey(key.PublicKey)
	if err != nil {
		return "", sig.keyID, fmt.Errorf("read the key of a signed request: %w", err)
	}
	base := signatureBase(r, machineID, digest, sig.params)
	sum := sha256.Sum256([]byte(base))
	if !p256.Verify(public, sum[:], sig.signature) {
		return "", sig.keyID, refusedError("the signature does not verify")
	}
	switch s.nonces.add(sig.nonce, now) {
	case nonceSeen:
		return "", sig.keyID, refusedError("the nonce was seen already")
	case noncesFull:
		return "", sig.keyID, refusedError("too many signed requests to remember their nonces")
	case nonceNew:
	}
	s.touch(r.Context(), key.ID, now)
	return key.UserID, sig.keyID, nil
}

// machineID returns the identifier of this machine, read once: it never changes while the service
// runs.
func (s *signed) machineID(ctx context.Context) (string, error) {
	s.machineMu.Lock()
	defer s.machineMu.Unlock()
	if s.machine != "" {
		return s.machine, nil
	}
	got, err := s.machines.Get(ctx)
	if err != nil {
		return "", fmt.Errorf("read the machine: %w", err)
	}
	if got.GetId() == "" {
		// A request without Hubloo-Machine would be meant for it.
		return "", errNoMachineID
	}
	s.machine = got.GetId()
	return s.machine, nil
}

// bodyDigest reads the body of r, at most MaxBody bytes, puts it back for the handler and returns
// its Content-Digest; ErrBodyTooLarge for a larger body, also when the listener capped it with
// http.MaxBytesReader.
func bodyDigest(r *http.Request) (string, error) {
	var body []byte
	if r.ContentLength > MaxBody {
		return "", ErrBodyTooLarge
	}
	if r.Body != nil && r.Body != http.NoBody {
		read, err := io.ReadAll(io.LimitReader(r.Body, MaxBody+1))
		var capped *http.MaxBytesError
		if errors.As(err, &capped) || len(read) > MaxBody {
			return "", ErrBodyTooLarge
		}
		if err != nil {
			return "", refusedError("the body cannot be read")
		}
		body = read
		r.Body = io.NopCloser(bytes.NewReader(body))
	}
	sum := sha256.Sum256(body)
	return "sha-256=:" + base64.StdEncoding.EncodeToString(sum[:]) + ":", nil
}

// clientCertificate refuses a request over TLS whose client certificate is not of the key that
// signed it.
func clientCertificate(r *http.Request, keyID string) error {
	if r.TLS == nil {
		return nil
	}
	if len(r.TLS.PeerCertificates) == 0 {
		return refusedError("the connection presents no client certificate")
	}
	certKeyID, err := p256.KeyID(r.TLS.PeerCertificates[0].RawSubjectPublicKeyInfo)
	if err != nil || certKeyID != keyID {
		return refusedError("the client certificate is not of the key that signed")
	}
	return nil
}

// header returns the value of the field name as a component of a signature: its lines, trimmed,
// joined by a comma and a space (RFC 9421, section 2.1).
func header(h http.Header, name string) string {
	values := h.Values(name)
	lines := make([]string, len(values))
	for i, line := range values {
		lines[i] = strings.TrimSpace(line)
	}
	return strings.Join(lines, ", ")
}

// touch records in the background that keyID signed a request at now, at most once a minute.
func (s *signed) touch(ctx context.Context, keyID string, now time.Time) {
	s.mu.Lock()
	last, seen := s.touched[keyID]
	if s.stopped || (seen && now.Sub(last) < touchEvery) {
		s.mu.Unlock()
		return
	}
	s.touched[keyID] = now
	s.touches.Add(1)
	s.mu.Unlock()
	go func() {
		defer s.touches.Done()
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), touchTimeout)
		defer cancel()
		if err := s.keys.Touch(ctx, keyID, now); err != nil {
			s.log.Warn().Err(err).Str("key_id", keyID).Msg("record the use of a key")
		}
	}()
}

// stop waits for the uses of the keys being recorded, and records no more.
func (s *signed) stop(ctx context.Context) error {
	s.mu.Lock()
	s.stopped = true
	s.mu.Unlock()
	done := make(chan struct{})
	go func() {
		s.touches.Wait()
		close(done)
	}()
	select {
	case <-done:
		return nil
	case <-ctx.Done():
		return fmt.Errorf("wait for the uses of the keys: %w", ctx.Err())
	}
}
