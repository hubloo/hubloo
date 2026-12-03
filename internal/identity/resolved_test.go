package identity_test

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/identity/identitytest"
)

func TestResolvedActsForTheUserOfTheContext(t *testing.T) {
	identitytest.Run(t,
		func(*testing.T) identitytest.Accepting {
			return identitytest.Accepting{Identity: identity.Resolved(), User: "usr_01", Request: func(t *testing.T) *http.Request {
				t.Helper()
				return httptest.NewRequestWithContext(identity.WithUser(t.Context(), "usr_01"), http.MethodGet, "/v1/stream", nil)
			}}
		},
		func(*testing.T) identitytest.Refusing {
			return identitytest.Refusing{Identity: identity.Resolved(), Request: func(t *testing.T) *http.Request {
				t.Helper()
				return httptest.NewRequestWithContext(identity.WithLocal(t.Context()), http.MethodGet, "/v1/stream", nil)
			}}
		})
}
