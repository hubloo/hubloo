// Package identity knows who a request acts for. Every query of the service is scoped to the user it
// answers.
package identity

import (
	"context"
	"errors"
	"net/http"
)

var (
	// ErrUnauthenticated is returned when a request acts for no known user.
	ErrUnauthenticated = errors.New("UNAUTHENTICATED")
	// ErrBodyTooLarge is returned when the body of a request is larger than the identity reads to
	// check it: the request is refused before it is known to act for anyone.
	ErrBodyTooLarge = errors.New("PAYLOAD_TOO_LARGE")
)

// Identity resolves the user a request acts for.
type Identity interface {
	// UserID returns the identifier of the user of r: ErrUnauthenticated when r acts for no user,
	// ErrBodyTooLarge when its body is too large to check, another error when the user cannot be
	// found.
	UserID(r *http.Request) (string, error)
}

// DefaultUserID returns the user a machine serves when it trusts whoever reaches it.
type DefaultUserID func(ctx context.Context) (string, error)

// FixedUser returns a DefaultUserID that always answers userID.
func FixedUser(userID string) DefaultUserID {
	return func(context.Context) (string, error) { return userID, nil }
}

// userKey is the key of the user in the context of a request.
type userKey struct{}

// WithUser returns ctx carrying the user a request acts for, once resolved, so that the handlers
// read it without resolving it again.
func WithUser(ctx context.Context, userID string) context.Context {
	return context.WithValue(ctx, userKey{}, userID)
}

// UserFrom returns the user WithUser put in ctx, or ErrUnauthenticated when there is none.
func UserFrom(ctx context.Context) (string, error) {
	userID, _ := ctx.Value(userKey{}).(string)
	if userID == "" {
		return "", ErrUnauthenticated
	}
	return userID, nil
}
