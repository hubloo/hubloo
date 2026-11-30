package api

import (
	"context"
	"errors"
	"net/http"

	"github.com/hubloo/hubloo/internal/identity"
)

// authenticated resolves the user of a request once and serves it with next, the user in the
// context of the request: next reads it with identity.UserFrom. A request that acts for no known
// user is answered UNAUTHENTICATED.
func authenticated(users identity.Identity, enc encoder, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		userID, err := users.UserID(r)
		switch {
		case err == nil:
			next.ServeHTTP(w, r.WithContext(identity.WithUser(r.Context(), userID)))
		case errors.Is(err, context.Canceled), errors.Is(err, context.DeadlineExceeded):
			enc.failure(w, r, err, "find the user of a request")
		case errors.Is(err, identity.ErrUnauthenticated):
			enc.log.Debug().Err(err).Msg("refuse a request without a user")
			enc.unauthenticated(w, r)
		default:
			enc.failure(w, r, err, "find the user of a request")
		}
	})
}

// unauthenticated answers a request that acts for no known user.
func (e encoder) unauthenticated(w http.ResponseWriter, r *http.Request) {
	e.error(w, r, http.StatusUnauthorized, identity.ErrUnauthenticated.Error(), "the request acts for no known user")
}
