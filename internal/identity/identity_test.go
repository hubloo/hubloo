package identity_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/identity"
)

func TestFixedUserAlwaysAnswersItsUser(t *testing.T) {
	got, err := identity.FixedUser("usr_01")(t.Context())

	require.NoError(t, err)
	assert.Equal(t, "usr_01", got)
}

func TestTheUserTravelsInTheContext(t *testing.T) {
	got, err := identity.UserFrom(identity.WithUser(t.Context(), "usr_01"))

	require.NoError(t, err)
	assert.Equal(t, "usr_01", got)
}

func TestAContextWithoutAUserIsUnauthenticated(t *testing.T) {
	for _, ctx := range []context.Context{t.Context(), identity.WithUser(t.Context(), "")} {
		_, err := identity.UserFrom(ctx)

		require.ErrorIs(t, err, identity.ErrUnauthenticated)
	}
}

func TestARequestIsLocalOnlyWhenMarked(t *testing.T) {
	assert.False(t, identity.IsLocal(t.Context()))
	assert.True(t, identity.IsLocal(identity.WithLocal(t.Context())))
}
