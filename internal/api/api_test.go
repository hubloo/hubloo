package api_test

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/api"
)

func TestHealthAnswersTheBuild(t *testing.T) {
	rec := httptest.NewRecorder()

	api.NewHandler(zerolog.Nop()).ServeHTTP(rec, httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/health", nil))

	assert.Equal(t, http.StatusOK, rec.Code)
	assert.Equal(t, "application/json", rec.Header().Get("Content-Type"))
	var health api.Health
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &health))
	assert.Equal(t, api.Health{Status: "ok", Version: "dev", Commit: "dev"}, health)
}

func TestHealthRefusesAnotherMethod(t *testing.T) {
	rec := httptest.NewRecorder()

	api.NewHandler(zerolog.Nop()).ServeHTTP(rec, httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/health", nil))

	assert.Equal(t, http.StatusMethodNotAllowed, rec.Code)
}
