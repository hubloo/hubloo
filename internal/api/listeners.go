package api

import (
	"bytes"
	"io"
	"net/http"
	"time"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/admin"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/pairing"
	"github.com/hubloo/hubloo/internal/stream"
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
// built with identity.Resolved, act for that person, and never as the local user.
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
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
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
	if err != nil {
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
