package store_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/store"
)

func TestTheContextOfAUnitOfWorkIsMarked(t *testing.T) {
	inside := store.ContextInTx(t.Context())

	assert.False(t, store.InTx(t.Context()))
	assert.True(t, store.InTx(inside))
	require.NoError(t, store.Outside(t.Context()))
	require.ErrorIs(t, store.Outside(inside), store.ErrNested)
}
