package identity

import "net/http"

type resolved struct{}

// Resolved returns the Identity of the routes of a listener whose handler resolved the user of
// each request before routing it: the user WithUser put in the context of the request, and
// ErrUnauthenticated without one. It resolves nobody itself, so a route behind it acts for no user
// its listener did not resolve.
func Resolved() Identity {
	return resolved{}
}

func (resolved) UserID(r *http.Request) (string, error) {
	return UserFrom(r.Context())
}
