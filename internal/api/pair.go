package api

import (
	"errors"
	"net"
	"net/http"
	"os"
	"sync"
	"time"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/pairing"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/user"
)

const (
	// pairLimit is how many pairings a client address may ask for in pairWindow.
	pairLimit  = 10
	pairWindow = time.Minute
	// maxLimited bounds the clients the limit counts in a window.
	maxLimited = 4096
	// maxPairBody bounds the body of a pairing, a few hundred bytes from the app.
	maxPairBody = 64 << 10
)

// pairRoute serves POST /v1/pair.
type pairRoute struct {
	pairings pairing.Pairing
	enc      encoder
	limits   *limiter
}

func (p pairRoute) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	peer := transport.PeerFrom(r.Context())
	if !p.limits.allow(peer.Address) {
		p.enc.log.Warn().Str("address", peer.Address).Msg("refuse a pairing: too many from the address")
		closeAfterAnswer(w)
		p.enc.error(w, r, http.StatusTooManyRequests, "RESOURCE_EXHAUSTED", "too many pairings from this address")
		return
	}
	if r.ContentLength > maxPairBody {
		closeAfterAnswer(w)
		p.enc.tooLarge(w, r)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxPairBody)
	req := &hubloov1.PairRequest{}
	if err := decode(r, req); err != nil {
		if tooLarge := (*http.MaxBytesError)(nil); errors.As(err, &tooLarge) {
			closeAfterAnswer(w)
			p.enc.tooLarge(w, r)
			return
		}
		if errors.Is(err, os.ErrDeadlineExceeded) {
			p.enc.timedOut(w, r, err)
			return
		}
		p.enc.error(w, r, http.StatusBadRequest, "INVALID_ARGUMENT", "the body is not a PairRequest")
		return
	}
	paired, err := p.pairings.Pair(r.Context(), req, peer)
	switch {
	case err == nil:
		p.enc.message(w, r, http.StatusOK, paired)
	case errors.Is(err, pairing.ErrRefused):
		closeAfterAnswer(w)
		p.enc.unauthenticated(w, r)
	case errors.Is(err, pairing.ErrInvalidArgument):
		p.enc.error(w, r, http.StatusBadRequest, pairing.ErrInvalidArgument.Error(), reason(err, pairing.ErrInvalidArgument.Error()))
	case errors.Is(err, user.ErrKeyExists):
		p.enc.error(w, r, http.StatusConflict, user.ErrKeyExists.Error(), "the key is held by another person, or revoked")
	case errors.Is(err, user.ErrNameTaken):
		p.enc.error(w, r, http.StatusConflict, user.ErrNameTaken.Error(), "another person took the name meanwhile")
	default:
		p.enc.failure(w, r, err, "pair a key")
	}
}

// closeAfterAnswer has the answer to a pairing refused close the connection. Most refusals come
// before the body is read whole, and Go's server, to keep a connection open, reads up to 256 KiB of
// a body left unread before it answers: a client that declared a body and stalls would wait for
// nothing. A client refused starts over on a new connection.
func closeAfterAnswer(w http.ResponseWriter) {
	w.Header().Set("Connection", "close")
}

// limiter allows each client at most about limit requests in any window: the requests of the
// current window, and those of the previous one in the share of it the sliding window still
// covers. A client is its address, the /64 of an IPv6 address, since one machine holds a whole /64.
// It counts maxLimited clients a window at most, and refuses any other: a flood of addresses
// costs neither memory nor time under its lock.
type limiter struct {
	limit  int
	window time.Duration
	now    func() time.Time

	mu       sync.Mutex
	start    time.Time
	current  map[string]int
	previous map[string]int
}

func newLimiter(limit int, window time.Duration, now func() time.Time) *limiter {
	return &limiter{limit: limit, window: window, now: now, current: map[string]int{}, previous: map[string]int{}}
}

// allow tells whether a request of address is within the limit, and counts it when it is.
func (l *limiter) allow(address string) bool {
	client := clientOf(address)
	l.mu.Lock()
	defer l.mu.Unlock()
	now := l.now()
	switch since := now.Sub(l.start); {
	case since >= 2*l.window:
		l.start, l.previous, l.current = now, map[string]int{}, map[string]int{}
	case since >= l.window:
		l.start, l.previous, l.current = l.start.Add(l.window), l.current, map[string]int{}
	}
	covered := 1 - float64(now.Sub(l.start))/float64(l.window)
	if float64(l.previous[client])*covered+float64(l.current[client]) >= float64(l.limit) {
		return false
	}
	if _, counted := l.current[client]; !counted && len(l.current) >= maxLimited {
		return false
	}
	l.current[client]++
	return true
}

// clientOf is the client a limit counts for address: the address, or the /64 of an IPv6 one.
func clientOf(address string) string {
	ip := net.ParseIP(address)
	if ip == nil || ip.To4() != nil {
		return address
	}
	return ip.Mask(net.CIDRMask(64, 128)).String() + "/64"
}
