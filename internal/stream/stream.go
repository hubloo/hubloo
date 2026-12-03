// Package stream serves the WebSocket of GET /v1/stream: the events of a user, the durable ones
// replayed from a sequence and then the live ones, without gap or duplicate.
package stream

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"net/http"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/rs/zerolog"
	"go.uber.org/fx"
	"google.golang.org/protobuf/encoding/protojson"

	"github.com/hubloo/hubloo/internal/bus"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/serverkey"
)

// MaxReplay is how many events a client may be behind and still be replayed; further behind, it
// reloads its sessions, which is cheaper than replaying.
const MaxReplay = 10_000

// PageSize is how many events a replay reads at a time.
const PageSize = 500

// PingInterval is how often the service checks a connection is alive, as the app does.
const PingInterval = 15 * time.Second

// ChallengeHeader carries the challenge of a client that asks the service to prove itself in the
// Hello: ChallengeSize random bytes in base64url without padding (docs/remote.md).
const ChallengeHeader = "Hubloo-Challenge"

// ChallengeSize is the size of a challenge, in bytes.
const ChallengeSize = serverkey.HelloChallengeSize

// errMalformedChallenge refuses a challenge that is not ChallengeSize bytes in base64url without
// padding.
var errMalformedChallenge = errors.New("MALFORMED_CHALLENGE")

// The reasons of a Resync, stable codes.
const (
	// ReasonAhead: the client knows events the service never wrote, from another database.
	ReasonAhead = "CURSOR_AHEAD"
	// ReasonTooFar: the client is more than MaxReplay events behind.
	ReasonTooFar = "CURSOR_TOO_FAR"
	// ReasonPruned: the events after the cursor of the client are no longer kept.
	ReasonPruned = "CURSOR_PRUNED"
)

// Module provides the Stream and closes its connections when the service stops. The EventSource
// comes from the module that journals the events, the StateSource from the one that stores the
// state.
var Module = fx.Module("stream",
	fx.Provide(NewStream),
	fx.Invoke(func(lc fx.Lifecycle, s Stream) { lc.Append(fx.StopHook(s.Shutdown)) }),
)

// EventSource reads the journal of the durable events of a user. The events of each user are
// numbered by consecutive sequences from 1, whatever the events of the other users: the stream
// tells a missing event from a gap in them.
type EventSource interface {
	// After returns at most limit events of the user whose sequence is greater than after, in
	// increasing order and without gap.
	After(ctx context.Context, userID string, after int64, limit int) ([]*hubloov1.Event, error)
	// Cursor returns the sequence of the last event of the user, which is also its number of
	// events journaled, 0 when there is none.
	Cursor(ctx context.Context, userID string) (int64, error)
}

// Stream serves the WebSocket of the events of the user of each request.
type Stream interface {
	http.Handler
	// Shutdown refuses new connections, closes the open ones and waits for them until ctx is done.
	Shutdown(ctx context.Context) error
	// Disconnect closes the open connections of the user, who opens them again if still allowed:
	// a key of the user was revoked, or the user removed.
	Disconnect(userID string)
	// Generation returns how many Disconnects happened so far. A handler that resolves the user of
	// a request before the stream serves it takes it first and puts it in the context of the
	// request (WithGeneration), so that a Disconnect landing in between still cuts the stream.
	Generation() uint64
}

// generationKey is the key of the generation of a stream in the context of its request.
type generationKey struct{}

// WithGeneration returns ctx carrying gen, the Generation taken before the user of the request was
// resolved: the stream counts the connection from it rather than from when it serves the request.
func WithGeneration(ctx context.Context, gen uint64) context.Context {
	return context.WithValue(ctx, generationKey{}, gen)
}

// GenerationFrom returns the generation WithGeneration put in ctx, and whether there is one.
func GenerationFrom(ctx context.Context) (uint64, bool) {
	gen, ok := ctx.Value(generationKey{}).(uint64)
	return gen, ok
}

// Options tune a Stream; DefaultOptions are those of the service.
type Options struct {
	// PingInterval is how often the service pings the client.
	PingInterval time.Duration
	// PingTimeout is how long the client has to answer a ping before it is deemed dead.
	PingTimeout time.Duration
	// WriteTimeout is how long a frame may take to write before the client is deemed too slow.
	WriteTimeout time.Duration
	// PageSize is how many events a replay reads at a time.
	PageSize int
	// MaxReplay is how many events a client may be behind and still be replayed.
	MaxReplay int64
}

// DefaultOptions returns the options of the service.
func DefaultOptions() Options {
	return Options{
		PingInterval: PingInterval,
		PingTimeout:  PingInterval,
		WriteTimeout: 10 * time.Second,
		PageSize:     PageSize,
		MaxReplay:    MaxReplay,
	}
}

type stream struct {
	identity identity.Identity
	bus      bus.Bus
	source   EventSource
	state    StateSource
	machines machine.MachineService
	log      zerolog.Logger
	opts     Options

	// stopped is cancelled by Shutdown and ends every connection.
	stopped context.Context
	stop    context.CancelFunc
	// mu orders the registration of connections against Shutdown, so that none starts once it
	// waits.
	mu      sync.Mutex
	closing bool
	conns   sync.WaitGroup
	// open holds the cancel of every open connection, by user, for Disconnect; guarded by mu.
	open map[string]map[*connection]context.CancelCauseFunc
	// gen counts the Disconnects, and lastCut holds, by user, the count at their last one; both are
	// guarded by mu. A connection that began before the last Disconnect of its user, its identity
	// maybe resolved with a key revoked since, is cut as soon as it is tracked.
	gen     uint64
	lastCut map[string]uint64
}

// NewStream returns the stream of the service with DefaultOptions.
func NewStream(id identity.Identity, b bus.Bus, source EventSource, state StateSource, machines machine.MachineService, log zerolog.Logger) Stream {
	return NewStreamWithOptions(id, b, source, state, machines, log, DefaultOptions())
}

// NewStreamWithOptions is NewStream tuned by opts.
func NewStreamWithOptions(id identity.Identity, b bus.Bus, source EventSource, state StateSource, machines machine.MachineService, log zerolog.Logger, opts Options) Stream {
	stopped, stop := context.WithCancel(context.Background())
	return &stream{
		identity: id, bus: b, source: source, state: state, machines: machines, log: log, opts: opts,
		stopped: stopped, stop: stop, open: map[string]map[*connection]context.CancelCauseFunc{},
		lastCut: map[string]uint64{},
	}
}

func (s *stream) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	began, taken := GenerationFrom(r.Context())
	if !taken {
		began = s.generation()
	}
	userID, err := s.identity.UserID(r)
	if errors.Is(err, identity.ErrUnauthenticated) {
		s.log.Warn().Err(err).Msg("refuse a stream")
		writeError(w, http.StatusUnauthorized, "UNAUTHENTICATED", "no user for this connection")
		return
	}
	if errors.Is(err, identity.ErrBodyTooLarge) {
		writeError(w, http.StatusRequestEntityTooLarge, identity.ErrBodyTooLarge.Error(), "the body is larger than the API accepts")
		return
	}
	if err != nil {
		s.log.Error().Err(err).Msg("find the user of a stream")
		writeError(w, http.StatusInternalServerError, "INTERNAL", "the user cannot be found")
		return
	}
	challenge, err := readChallenge(r)
	if err != nil {
		s.log.Debug().Err(err).Msg("refuse a stream")
		writeError(w, http.StatusBadRequest, "INVALID_ARGUMENT",
			fmt.Sprintf("%s is not one value of %d bytes in base64url without padding", ChallengeHeader, ChallengeSize))
		return
	}
	if !s.register() {
		writeError(w, http.StatusServiceUnavailable, "SHUTTING_DOWN", "the service is stopping")
		return
	}
	defer s.conns.Done()
	ws, err := websocket.Accept(w, r, nil)
	if err != nil {
		// Accept has already answered the request.
		s.log.Debug().Err(err).Msg("refuse a websocket handshake")
		return
	}
	c := &connection{
		stream: s, ws: ws, userID: userID, began: began, challenge: challenge,
		log:          s.log.With().Str("user_id", userID).Logger(),
		fingerprints: make(chan fingerprinted, 1),
	}
	c.serve(r.Context())
}

// readChallenge returns the challenge of the request, nil when it carries none.
func readChallenge(r *http.Request) ([]byte, error) {
	values := r.Header.Values(ChallengeHeader)
	if len(values) == 0 {
		return nil, nil
	}
	if len(values) > 1 {
		return nil, fmt.Errorf("%d challenges: %w", len(values), errMalformedChallenge)
	}
	challenge, err := base64.RawURLEncoding.Strict().DecodeString(values[0])
	if err != nil || len(challenge) != ChallengeSize {
		return nil, errMalformedChallenge
	}
	return challenge, nil
}

// register counts a new connection, unless the stream is shutting down.
func (s *stream) register() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closing {
		return false
	}
	s.conns.Add(1)
	return true
}

func (s *stream) Generation() uint64 {
	return s.generation()
}

// generation returns how many Disconnects happened so far.
func (s *stream) generation() uint64 {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.gen
}

// track records the cancel of c until untrack, for Disconnect.
func (s *stream) track(c *connection, cancel context.CancelCauseFunc) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.open[c.userID] == nil {
		s.open[c.userID] = map[*connection]context.CancelCauseFunc{}
	}
	s.open[c.userID][c] = cancel
	if s.lastCut[c.userID] > c.began {
		cancel(errDisconnected)
	}
}

// untrack forgets c once it ends.
func (s *stream) untrack(c *connection) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.open[c.userID], c)
	if len(s.open[c.userID]) == 0 {
		delete(s.open, c.userID)
	}
}

func (s *stream) Disconnect(userID string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.gen++
	s.lastCut[userID] = s.gen
	for _, cancel := range s.open[userID] {
		cancel(errDisconnected)
	}
}

func (s *stream) Shutdown(ctx context.Context) error {
	s.mu.Lock()
	s.closing = true
	s.mu.Unlock()
	s.stop()
	done := make(chan struct{})
	go func() {
		s.conns.Wait()
		close(done)
	}()
	select {
	case <-done:
		return nil
	case <-ctx.Done():
		return fmt.Errorf("close the streams: %w", ctx.Err())
	}
}

// writeError answers a request refused before the WebSocket opens with the error envelope of the
// API, in JSON since no protobuf has been negotiated yet.
func writeError(w http.ResponseWriter, status int, code, message string) {
	body, err := protojson.Marshal(&hubloov1.Error{Code: code, Message: message})
	if err != nil {
		http.Error(w, code, status)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_, _ = w.Write(body)
}

// emptySource is an EventSource with no event at all.
type emptySource struct{}

// NewEmptySource returns an EventSource with no event, which the service serves until it journals
// its events.
func NewEmptySource() EventSource {
	return emptySource{}
}

func (emptySource) After(context.Context, string, int64, int) ([]*hubloov1.Event, error) {
	return nil, nil
}

func (emptySource) Cursor(context.Context, string) (int64, error) {
	return 0, nil
}

// errStopped, errDead and errClientGone tell why a connection ended.
var (
	errStopped = errors.New("SHUTTING_DOWN")
	// errDisconnected ends the connections of a user whose access changed.
	errDisconnected = errors.New("DISCONNECTED")
	errDead         = errors.New("PING_TIMEOUT")
	errClientGone   = errors.New("CLIENT_GONE")
)
