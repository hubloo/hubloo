// Package user knows the users of the service, the owners of everything it keeps: the default user,
// whom the Unix socket serves, and the people paired with the service, whom the network listener
// serves. Every record names its user.
package user

import (
	"context"
	"errors"
	"time"
)

// DefaultName is the name of the default user.
const DefaultName = "default"

var (
	// ErrNotFound is returned when the user does not exist, or was removed.
	ErrNotFound = errors.New("USER_NOT_FOUND")
	// ErrNameTaken is returned when another user goes by the name already.
	ErrNameTaken = errors.New("USER_NAME_TAKEN")
	// ErrDefaultUser is returned when removing the default user, whom the Unix socket serves.
	ErrDefaultUser = errors.New("DEFAULT_USER")
)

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
	// Create creates a user with a name; ErrNameTaken when another user goes by it.
	Create(ctx context.Context, name string) (*User, error)
	// Get returns a user, or ErrNotFound.
	Get(ctx context.Context, id string) (*User, error)
	// FindByName returns the user who goes by name, or ErrNotFound.
	FindByName(ctx context.Context, name string) (*User, error)
	// List returns every user, the first created first: what the service does for all of them,
	// such as resuming their sessions when it starts, goes through it.
	List(ctx context.Context) ([]*User, error)
	// Remove removes a user: no method finds them from then on and their name is free again,
	// while the records that name them stay theirs. The conversations of their sessions, live and
	// deleted, join those the default user deleted, so that the import never brings them in, and
	// their keys are deleted, so that no key of theirs is found, even one added meanwhile, as are
	// their spaces and their tasks.
	// ErrNotFound for an unknown user, ErrDefaultUser for the default one.
	Remove(ctx context.Context, id string) error
}
