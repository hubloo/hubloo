// Package identitytest is the contract every Identity passes.
package identitytest

import (
	"net/http"
	"sync"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/identity"
)

// Accepting is an identity with a request it accepts as acting for User.
type Accepting struct {
	Identity identity.Identity
	// Request returns a new request the identity accepts.
	Request func(t *testing.T) *http.Request
	User    string
}

// Refusing is an identity with a request it refuses.
type Refusing struct {
	Identity identity.Identity
	// Request returns a new request the identity refuses.
	Request func(t *testing.T) *http.Request
}

// Run runs the contract against the identities accepting and refusing return, each new.
func Run(t *testing.T, accepting func(t *testing.T) Accepting, refusing func(t *testing.T) Refusing) {
	t.Helper()

	t.Run("answers the user of a request it accepts", func(t *testing.T) {
		c := accepting(t)

		got, err := c.Identity.UserID(c.Request(t))

		require.NoError(t, err)
		assert.NotEmpty(t, got)
		assert.Equal(t, c.User, got)
	})

	t.Run("answers the same user to every request, even at once", func(t *testing.T) {
		c := accepting(t)
		const requests = 10
		got := make([]string, requests)
		errs := make([]error, requests)
		var wg sync.WaitGroup
		for i := range requests {
			r := c.Request(t)
			wg.Go(func() { got[i], errs[i] = c.Identity.UserID(r) })
		}
		wg.Wait()

		for i := range requests {
			require.NoError(t, errs[i])
			assert.Equal(t, c.User, got[i])
		}
	})

	t.Run("refuses a request with ErrUnauthenticated and no user", func(t *testing.T) {
		c := refusing(t)

		got, err := c.Identity.UserID(c.Request(t))

		require.ErrorIs(t, err, identity.ErrUnauthenticated)
		assert.Empty(t, got)
	})
}
