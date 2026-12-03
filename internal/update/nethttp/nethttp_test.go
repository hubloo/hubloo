package nethttp_test

import (
	"bytes"
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/update/nethttp"
)

func serve(t *testing.T, handler http.HandlerFunc) *httptest.Server {
	t.Helper()
	srv := httptest.NewTLSServer(handler)
	t.Cleanup(srv.Close)
	return srv
}

func TestDownloadWritesWhatTheURLServes(t *testing.T) {
	srv := serve(t, func(w http.ResponseWriter, r *http.Request) {
		assert.Equal(t, "/service-appcast.xml", r.URL.Path)
		assert.Equal(t, "no-cache", r.Header.Get("Cache-Control"))
		_, _ = w.Write([]byte("<rss/>"))
	})
	var out bytes.Buffer

	require.NoError(t, nethttp.NewWith(srv.Client()).Download(t.Context(), srv.URL+"/service-appcast.xml", &out, 6))

	assert.Equal(t, "<rss/>", out.String())
}

func TestDownloadRefusesMoreThanItsLimit(t *testing.T) {
	srv := serve(t, func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("<rss/>")) })

	err := nethttp.NewWith(srv.Client()).Download(t.Context(), srv.URL, &bytes.Buffer{}, 5)

	require.ErrorIs(t, err, nethttp.ErrTooLarge)
}

func TestDownloadFailsOnAnAnswerOtherThanOK(t *testing.T) {
	srv := serve(t, func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNotFound) })

	err := nethttp.NewWith(srv.Client()).Download(t.Context(), srv.URL, &bytes.Buffer{}, 10)

	require.ErrorContains(t, err, "the server answered 404 Not Found")
}

func TestDownloadFailsWithoutAServer(t *testing.T) {
	srv := serve(t, func(http.ResponseWriter, *http.Request) {})
	srv.Close()

	require.ErrorContains(t, nethttp.New().Download(t.Context(), srv.URL, &bytes.Buffer{}, 10), "download")
	require.ErrorContains(t, nethttp.New().Download(t.Context(), "://", &bytes.Buffer{}, 10), "prepare the request")
}

func TestDownloadFailsWhenTheBodyIsCutOff(t *testing.T) {
	srv := serve(t, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Length", "100")
		_, _ = w.Write([]byte("short"))
	})

	err := nethttp.NewWith(srv.Client()).Download(t.Context(), srv.URL, &bytes.Buffer{}, 1000)

	require.ErrorContains(t, err, "download")
}

func TestDownloadEndsWithItsContext(t *testing.T) {
	srv := serve(t, func(http.ResponseWriter, *http.Request) {})
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	require.ErrorIs(t, nethttp.NewWith(srv.Client()).Download(ctx, srv.URL, &bytes.Buffer{}, 10), context.Canceled)
}
