// Package user knows the users of the service, the owners of everything it keeps. There is one
// today, the default user; every record already names its user so that more can come.
package user

import (
	"context"
	"errors"
	"time"
)

// DefaultName is the name of the default user.
const DefaultName = "default"

// ErrNotFound is returned when the user does not exist.
var ErrNotFound = errors.New("USER_NOT_FOUND")

// User is a user of the service.
type User struct {
	// ID is a TypeID with the prefix usr.
	ID string
	// Name is the name the user goes by.
	Name string
	// CreateTime is when the user was created.
	CreateTime time.Time
}

// UserRepository stores the users.
type UserRepository interface {
	// EnsureDefault returns the default user, the first one created, creating it when there is no
	// user yet.
	EnsureDefault(ctx context.Context) (*User, error)
	// Create creates a user with a name.
	Create(ctx context.Context, name string) (*User, error)
	// Get returns a user, or ErrNotFound.
	Get(ctx context.Context, id string) (*User, error)
	// List returns every user, the first created first: what the service does for all of them,
	// such as resuming their sessions when it starts, goes through it.
	List(ctx context.Context) ([]*User, error)
}
