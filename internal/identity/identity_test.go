package identity_test

import (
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
