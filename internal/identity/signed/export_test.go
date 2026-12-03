package signed

import "github.com/hubloo/hubloo/internal/identity"

// LimitNonces makes id, a signed Identity, remember at most limit nonces.
func LimitNonces(id identity.Identity, limit int) {
	id.(*signed).nonces = newNonces(NonceWindow, limit)
}
