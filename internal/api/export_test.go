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

// ToolsTimeout bounds the look at the tools of the machine, for the tests.
const ToolsTimeout = toolsTimeout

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

// SetBodyDeadlines sets how long the network handlers built from then on wait for the next bytes of
// a body, and for a whole body, until the test ends, and returns the function that sets them back.
func SetBodyDeadlines(idle, most time.Duration) func() {
	beforeIdle, beforeMax := bodyIdle, bodyMax
	bodyIdle, bodyMax = idle, most
	return func() { bodyIdle, bodyMax = beforeIdle, beforeMax }
}

// MaxLimited exposes maxLimited to the tests.
const MaxLimited = maxLimited
