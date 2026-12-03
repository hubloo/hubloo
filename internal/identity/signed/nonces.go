package signed

import (
	"sync"
	"time"
)

// nonceState is what nonces.add found.
type nonceState int

const (
	// nonceNew is a nonce not seen within the window, now remembered.
	nonceNew nonceState = iota
	// nonceSeen is a nonce seen within the window.
	nonceSeen
	// noncesFull is a nonce not seen, which the cache holds no room for.
	noncesFull
)

// nonces remembers the nonces seen within a window, its end included, at most limit at once. A nonce
// it has no room for is refused rather than one forgotten early, which would let a request be
// replayed. They live in memory only: a restart forgets them, so a request signed less than MaxSkew
// before it may be served once more after it, which the commands of the API, idempotent, bear.
type nonces struct {
	window time.Duration

	mu sync.Mutex
	// until is the last time each nonce remembered is refused at; it may be seen again after.
	until map[string]time.Time
	// queue holds the nonces in the order they were seen, a ring of limit entries from head.
	queue []seenNonce
	head  int
	size  int
}

type seenNonce struct {
	nonce string
	until time.Time
}

func newNonces(window time.Duration, limit int) *nonces {
	return &nonces{window: window, until: map[string]time.Time{}, queue: make([]seenNonce, limit)}
}

// add remembers nonce as seen at now, unless it was seen within the window or there is no room.
func (n *nonces) add(nonce string, now time.Time) nonceState {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.forget(now)
	if until, ok := n.until[nonce]; ok && !until.Before(now) {
		return nonceSeen
	}
	if n.size == len(n.queue) {
		return noncesFull
	}
	until := now.Add(n.window)
	n.until[nonce] = until
	n.queue[(n.head+n.size)%len(n.queue)] = seenNonce{nonce: nonce, until: until}
	n.size++
	return nonceNew
}

// forget drops the nonces whose window has passed, the oldest first.
func (n *nonces) forget(now time.Time) {
	for n.size > 0 {
		oldest := n.queue[n.head]
		if !oldest.until.Before(now) {
			return
		}
		// A nonce seen again once its window passed is remembered anew, under a later time.
		if n.until[oldest.nonce].Equal(oldest.until) {
			delete(n.until, oldest.nonce)
		}
		n.queue[n.head] = seenNonce{}
		n.head = (n.head + 1) % len(n.queue)
		n.size--
	}
}
