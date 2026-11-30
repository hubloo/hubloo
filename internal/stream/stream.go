// Package stream serves the WebSocket of GET /v1/stream: the events of a user, the durable ones
// replayed from a sequence and then the live ones, without gap or duplicate.
package stream

import (
	"context"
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
)

// MaxReplay is how many events a client may be behind and still be replayed; further behind, it
// reloads its sessions, which is cheaper than replaying.
const MaxReplay = 10_000

// PageSize is how many events a replay reads at a time.
const PageSize = 500

// PingInterval is how often the service checks a connection is alive, as the app does.
const PingInterval = 15 * time.Second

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
		stopped: stopped, stop: stop,
	}
}

func (s *stream) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	userID, err := s.identity.UserID(r)
	if errors.Is(err, identity.ErrUnauthenticated) {
		s.log.Warn().Err(err).Msg("refuse a stream")
		writeError(w, http.StatusUnauthorized, "UNAUTHENTICATED", "no user for this connection")
		return
	}
	if err != nil {
		s.log.Error().Err(err).Msg("find the user of a stream")
		writeError(w, http.StatusInternalServerError, "INTERNAL", "the user cannot be found")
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
		stream: s, ws: ws, userID: userID, log: s.log.With().Str("user_id", userID).Logger(),
		fingerprints: make(chan fingerprinted, 1),
	}
	c.serve(r.Context())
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
	errStopped    = errors.New("SHUTTING_DOWN")
	errDead       = errors.New("PING_TIMEOUT")
	errClientGone = errors.New("CLIENT_GONE")
)
