// Package api serves the REST routes of the service.
package api

import (
	"encoding/json"
	"net/http"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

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

// NewHandler returns the handler serving every route of the API.
func NewHandler(log zerolog.Logger) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/health", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, log, http.StatusOK, Health{Status: "ok", Version: version.Version, Commit: version.Commit})
	})
	return mux
}

func writeJSON(w http.ResponseWriter, log zerolog.Logger, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	if err := json.NewEncoder(w).Encode(body); err != nil {
		log.Warn().Err(err).Msg("write the response")
	}
}
