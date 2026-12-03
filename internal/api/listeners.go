package api

import (
	"bytes"
	"errors"
	"io"
	"net/http"
	"os"
	"time"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/admin"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/pairing"
	"github.com/hubloo/hubloo/internal/stream"
)

// bodyIdle bounds the wait for the next bytes of a body on the network listener, and bodyMax the
// reading of a whole body: a client that stalls, or trickles, holds a connection and a goroutine no
// longer.
var (
	bodyIdle = 30 * time.Second
	bodyMax  = 10 * time.Minute
)

// NewSocketHandler returns the handler of the Unix socket: api, the routes of the API built with
// the identity of the socket, and the routes of the administration, every request marked as one of
// the local user. Only the socket is served by it.
func NewSocketHandler(api http.Handler, pairings pairing.Pairing, people admin.Admin, log zerolog.Logger) http.Handler {
	mux := http.NewServeMux()
	mux.Handle(adminPrefix, adminRoutes{pairings: pairings, people: people, enc: encoder{log: log}}.handler())
	mux.Handle("/", api)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mux.ServeHTTP(w, r.WithContext(identity.WithLocal(r.Context())))
	})
}

// NewNetworkHandler returns the handler of the network listener. The pairing is told apart first:
// served without identity while a code is pending, reading at most maxPairBody of its body, and
// answered as any request without a signature otherwise, without reading its body; every refusal
// of it closes the connection. Every other request is read whole, at most the largest body the API
// accepts, then acts for the person signed resolves, once, before any route: one it refuses is
// answered UNAUTHENTICATED and reaches nothing, an unknown route and the health included. routes,
// built with identity.Resolved, act for that person, and never as the local user. The bytes of a
// body must keep coming, bodyIdle at most apart and bodyMax in all, or the request is answered
// DEADLINE_EXCEEDED; once the body is read whole, nothing bounds the route that answers.
func NewNetworkHandler(
	signed identity.Identity, pairings pairing.Pairing, events stream.Stream, routes http.Handler, log zerolog.Logger,
) http.Handler {
	return newNetworkHandler(signed, pairings, events, routes, log, time.Now)
}

// newNetworkHandler is NewNetworkHandler with the clock of the limit of the pairing.
func newNetworkHandler(
	signed identity.Identity, pairings pairing.Pairing, events stream.Stream, routes http.Handler, log zerolog.Logger,
	now func() time.Time,
) http.Handler {
	enc := encoder{log: log}
	pair := pairRoute{pairings: pairings, enc: enc, limits: newLimiter(pairLimit, pairWindow, now)}
	resolved := authenticated(signed, enc, routes)
	idle, most := bodyIdle, bodyMax
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// The body is bounded before anything reads it. A body a refusal leaves unread, which Go's
		// server reads what is left of after the answer, stays within the same bound.
		r.Body = deadlineBody{ReadCloser: r.Body, deadline: newBodyDeadline(w, idle, most, log)}
		// The pairing reads a few KiB of its body at most, itself: it is told apart before any body
		// is read.
		if r.Method == http.MethodPost && r.URL.Path == pairPath {
			if !pairings.Pending() {
				closeAfterAnswer(w)
				enc.unauthenticated(w, r)
				return
			}
			pair.ServeHTTP(w, r)
			return
		}
		if !enc.bounded(w, r) {
			return
		}
		// A stream counts from before its key is looked up: a revocation landing in between still
		// closes it.
		resolved.ServeHTTP(w, r.WithContext(stream.WithGeneration(r.Context(), events.Generation())))
	})
}

// bounded reads the body of r, at most the largest the API accepts, and puts it back for the
// signature and the route to read it whole; it answers PAYLOAD_TOO_LARGE to a larger one, before
// anything checks its signature.
func (e encoder) bounded(w http.ResponseWriter, r *http.Request) bool {
	if r.ContentLength > maxMessageBody {
		e.tooLarge(w, r)
		return false
	}
	body, err := io.ReadAll(io.LimitReader(r.Body, maxMessageBody+1))
	switch {
	case errors.Is(err, os.ErrDeadlineExceeded):
		e.timedOut(w, r, err)
		return false
	case err != nil:
		e.error(w, r, http.StatusBadRequest, "INVALID_ARGUMENT", "the body cannot be read")
		return false
	}
	if len(body) > maxMessageBody {
		e.tooLarge(w, r)
		return false
	}
	r.Body = io.NopCloser(bytes.NewReader(body))
	return true
}

// timedOut answers a request whose body stopped coming, or took longer than bodyMax, and closes the
// connection, where the rest of the body may still come.
func (e encoder) timedOut(w http.ResponseWriter, r *http.Request, err error) {
	e.log.Debug().Err(err).Msg("refuse a body that does not come in time")
	closeAfterAnswer(w)
	e.error(w, r, http.StatusRequestTimeout, "DEADLINE_EXCEEDED", "the body did not come in time")
}

// bodyDeadline bounds the reading of the body of a request by the read deadline of its connection.
type bodyDeadline struct {
	rc   *http.ResponseController
	idle time.Duration
	// end is when the whole body must have come.
	end time.Time
	log zerolog.Logger
}

// newBodyDeadline starts bounding the body of the request w answers: its first bytes must come
// within idle, the whole of it within most.
func newBodyDeadline(w http.ResponseWriter, idle, most time.Duration, log zerolog.Logger) bodyDeadline {
	d := bodyDeadline{rc: http.NewResponseController(w), idle: idle, end: time.Now().Add(most), log: log}
	d.extend()
	return d
}

// extend gives the next bytes of the body idle more, never past end.
func (d bodyDeadline) extend() {
	next := time.Now().Add(d.idle)
	if next.After(d.end) {
		next = d.end
	}
	d.set(next)
}

// lift takes the deadline off the connection once the body is read whole, so that the route that
// answers takes as long as it needs: while it runs, Go's server reads the connection to notice a
// client that leaves, from before the handler for a request without a body, and a deadline left on
// would cancel the request when it passes.
func (d bodyDeadline) lift() {
	d.set(time.Time{})
}

func (d bodyDeadline) set(t time.Time) {
	// A writer without a connection, as a recorder, has no deadline to set.
	if err := d.rc.SetReadDeadline(t); err != nil && !errors.Is(err, http.ErrNotSupported) {
		d.log.Debug().Err(err).Msg("set the read deadline of a body")
	}
}

// deadlineBody is a body whose reads move its deadline: each read that brings bytes extends it,
// and the end of the body lifts it.
type deadlineBody struct {
	io.ReadCloser
	deadline bodyDeadline
}

func (b deadlineBody) Read(p []byte) (int, error) {
	n, err := b.ReadCloser.Read(p)
	switch {
	// The last bytes come with the end of the body, which lifts the deadline rather than extend it.
	case errors.Is(err, io.EOF):
		b.deadline.lift()
	case n > 0:
		b.deadline.extend()
	}
	return n, err //nolint:wrapcheck // a body ends with io.EOF itself, and its caller tells the errors apart
}
