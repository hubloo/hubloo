// Package keystoretest is the contract every KeyStore passes.
package keystoretest

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/keystore"
)

// Run runs the contract against the KeyStores open returns, each one new and empty.
func Run(t *testing.T, open func(t *testing.T) keystore.KeyStore) {
	t.Helper()

	t.Run("returns a key of the key size", func(t *testing.T) {
		key, err := open(t).Key(t.Context())

		require.NoError(t, err)
		assert.Len(t, key, keystore.KeySize)
		assert.NotEqual(t, make([]byte, keystore.KeySize), key)
	})

	t.Run("returns the same key every time", func(t *testing.T) {
		store := open(t)

		first, err := store.Key(t.Context())
		require.NoError(t, err)
		second, err := store.Key(t.Context())
		require.NoError(t, err)

		assert.Equal(t, first, second)
	})

	t.Run("gives each store its own key", func(t *testing.T) {
		first, err := open(t).Key(t.Context())
		require.NoError(t, err)
		second, err := open(t).Key(t.Context())
		require.NoError(t, err)

		assert.NotEqual(t, first, second)
	})

	t.Run("keeps its key from the callers", func(t *testing.T) {
		store := open(t)
		key, err := store.Key(t.Context())
		require.NoError(t, err)
		kept := append([]byte(nil), key...)

		key[0] ^= 0xff
		again, err := store.Key(t.Context())

		require.NoError(t, err)
		assert.Equal(t, kept, again)
	})
}
