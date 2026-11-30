// Package identity knows who a request acts for. Every query of the service is scoped to the user it
// answers.
package identity

import (
	"context"
	"errors"
	"net/http"
)

// ErrUnauthenticated is returned when a request acts for no known user.
var ErrUnauthenticated = errors.New("UNAUTHENTICATED")

// Identity resolves the user a request acts for.
type Identity interface {
	// UserID returns the identifier of the user of r: ErrUnauthenticated when r acts for no user,
	// another error when the user cannot be found.
	UserID(r *http.Request) (string, error)
}

// DefaultUserID returns the user a machine serves when it trusts whoever reaches it.
type DefaultUserID func(ctx context.Context) (string, error)

// FixedUser returns a DefaultUserID that always answers userID.
func FixedUser(userID string) DefaultUserID {
	return func(context.Context) (string, error) { return userID, nil }
}
