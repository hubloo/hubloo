// Package local is the identity of a local machine: whoever can open its Unix socket, which only the
// owner of the service can, is the default user of the machine.
package local

import (
	"fmt"
	"net/http"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/identity"
)

// Module provides the local Identity; the DefaultUserID comes from the module that knows the users.
var Module = fx.Module("local", fx.Provide(New))

type local struct {
	defaultUser identity.DefaultUserID
}

// New returns the identity that answers the default user for every request.
func New(defaultUser identity.DefaultUserID) identity.Identity {
	return &local{defaultUser: defaultUser}
}

func (l *local) UserID(r *http.Request) (string, error) {
	userID, err := l.defaultUser(r.Context())
	if err != nil {
		return "", fmt.Errorf("find the default user: %w: %w", identity.ErrUnauthenticated, err)
	}
	if userID == "" {
		return "", identity.ErrUnauthenticated
	}
	return userID, nil
}
