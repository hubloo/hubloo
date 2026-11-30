package local_test

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/identity/identitytest"
	"github.com/hubloo/hubloo/internal/identity/local"
)

func TestContract(t *testing.T) {
	identitytest.Run(t,
		func(*testing.T) identitytest.Accepting {
			return identitytest.Accepting{Identity: local.New(identity.FixedUser("usr_01")), Request: request, User: "usr_01"}
		},
		func(*testing.T) identitytest.Refusing {
			return identitytest.Refusing{Identity: local.New(identity.FixedUser("")), Request: request}
		})
}

func request(t *testing.T) *http.Request {
	t.Helper()
	return httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/stream", nil)
}

func TestUserIDAnswersTheDefaultUser(t *testing.T) {
	got, err := local.New(identity.FixedUser("usr_01")).UserID(request(t))

	require.NoError(t, err)
	assert.Equal(t, "usr_01", got)
}

func TestUserIDRefusesWhenThereIsNoUserYet(t *testing.T) {
	_, err := local.New(identity.FixedUser("")).UserID(request(t))

	require.ErrorIs(t, err, identity.ErrUnauthenticated)
}

func TestUserIDFailsWithoutRefusingWhenTheDefaultUserCannotBeRead(t *testing.T) {
	disk := errors.New("disk")
	broken := func(context.Context) (string, error) { return "", disk }

	_, err := local.New(broken).UserID(request(t))

	require.ErrorIs(t, err, disk)
	require.NotErrorIs(t, err, identity.ErrUnauthenticated)
}
