package api

import (
	"net/http"
	"time"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/admin"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/pairing"
	"github.com/hubloo/hubloo/internal/stream"
)

// MaxMessageBody is the largest body a route takes, for the tests.
const MaxMessageBody = maxMessageBody

// NewNetworkHandlerAt is NewNetworkHandler with now the clock of the limit of the pairing.
func NewNetworkHandlerAt(
	signed identity.Identity, pairings pairing.Pairing, events stream.Stream, routes http.Handler, log zerolog.Logger,
	now func() time.Time,
) http.Handler {
	return newNetworkHandler(signed, pairings, events, routes, log, now)
}

// AdminRoutes returns the routes of the administration alone, without the handler of the socket
// that marks its requests local.
func AdminRoutes(pairings pairing.Pairing, people admin.Admin, log zerolog.Logger) http.Handler {
	return adminRoutes{pairings: pairings, people: people, enc: encoder{log: log}}.handler()
}

// MaxLimited exposes maxLimited to the tests.
const MaxLimited = maxLimited
