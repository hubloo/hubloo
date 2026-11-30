// Package api serves the REST routes of the service. The routes are those the services of proto/
// declare with google.api.http; a test checks that both agree.
package api

import (
	"encoding/json"
	"net/http"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/pkg/version"
)

// Module provides the HTTP handler of the API.
var Module = fx.Module("api", fx.Provide(NewHandler))

// Health is the answer of GET /v1/health.
type Health struct {
	Status  string `json:"status"`
	Version string `json:"version"`
	Commit  string `json:"commit"`
}

// Route is a method and a path pattern the API serves.
type Route struct {
	Method string
	Path   string
}

// routes are the routes of the API, in the patterns of the proto annotations.
var routes = []Route{
	{Method: http.MethodGet, Path: "/v1/machine"},
}

// Routes returns the routes the API serves.
func Routes() []Route {
	return append([]Route(nil), routes...)
}

// NewHandler returns the handler serving every route of the API.
func NewHandler(machines machine.MachineService, log zerolog.Logger) http.Handler {
	enc := encoder{log: log}
	mux := http.NewServeMux()
	// The health answers before anything else, for the process managers and `hubloo doctor`: plain
	// JSON outside the proto services.
	mux.HandleFunc("GET /v1/health", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", contentTypeJSON)
		if err := json.NewEncoder(w).Encode(Health{Status: "ok", Version: version.Version, Commit: version.Commit}); err != nil {
			log.Warn().Err(err).Msg("write the health")
		}
	})
	mux.HandleFunc("GET /v1/machine", func(w http.ResponseWriter, r *http.Request) {
		got, err := machines.Get(r.Context())
		if err != nil {
			log.Error().Err(err).Msg("read the machine")
			enc.error(w, r, http.StatusInternalServerError, "INTERNAL", "the machine cannot be read")
			return
		}
		enc.message(w, r, http.StatusOK, &hubloov1.GetMachineResponse{Machine: got})
	})
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		enc.error(w, r, http.StatusNotFound, "NOT_FOUND", "no route "+r.Method+" "+r.URL.Path)
	})
	return mux
}
