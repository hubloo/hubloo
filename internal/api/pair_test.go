package api_test

import (
	"bufio"
	"bytes"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/api"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/pairing"
	pairingmocks "github.com/hubloo/hubloo/internal/pairing/mocks"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/user"
)

// clock is a clock the test moves.
type clock struct {
	mu  sync.Mutex
	now time.Time
}

func (c *clock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

func (c *clock) advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.now = c.now.Add(d)
}

// pairing returns the network handler with a code pending in pairings, on the clock.
func pairingHandler(t *testing.T, pairings *pairingmocks.Pairing, now *clock) http.Handler {
	t.Helper()
	pairings.EXPECT().Pending().Return(true).Maybe()
	return api.NewNetworkHandlerAt(signedIdentity{}, pairings, generations(t), &recorder{}, zerolog.Nop(), now.Now)
}

// pair sends req to POST /v1/pair from the peer, in protobuf.
func pair(t *testing.T, handler http.Handler, req *hubloov1.PairRequest, peer transport.Peer) *httptest.ResponseRecorder {
	t.Helper()
	body, err := proto.Marshal(req)
	require.NoError(t, err)
	r := httptest.NewRequestWithContext(transport.WithPeer(t.Context(), peer), http.MethodPost, "/v1/pair", bytes.NewReader(body))
	r.Header.Set("Content-Type", api.ContentTypeProtobuf)
	r.Header.Set("Accept", api.ContentTypeProtobuf)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, r)
	return rec
}

var pairRequest = &hubloov1.PairRequest{CodeId: "pcd_01", PublicKey: []byte{1}, Proof: []byte{2}}

func TestThePairingIsServedWithoutSignatureWhileACodeIsPending(t *testing.T) {
	pairings := pairingmocks.NewPairing(t)
	peer := transport.Peer{Address: "203.0.113.7", Certified: true, Key: []byte{1}}
	answer := &hubloov1.PairResponse{User: &hubloov1.User{Id: "usr_01", Name: "antoine"}, Machine: studio}
	pairings.EXPECT().Pair(mock.Anything, mock.MatchedBy(func(r *hubloov1.PairRequest) bool {
		return proto.Equal(r, pairRequest)
	}), peer).Return(answer, nil)

	rec := pair(t, pairingHandler(t, pairings, &clock{}), pairRequest, peer)

	require.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.PairResponse
	require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got))
	assert.True(t, proto.Equal(answer, &got))
}

func TestThePairingAnswersItsFailures(t *testing.T) {
	for _, tc := range []struct {
		err    error
		status int
		code   string
		// closes tells whether the answer closes the connection, as a refusal does.
		closes bool
	}{
		{err: fmt.Errorf("wrong proof: %w", pairing.ErrRefused), status: http.StatusUnauthorized, code: "UNAUTHENTICATED", closes: true},
		{err: fmt.Errorf("%w: not P-256", pairing.ErrInvalidArgument), status: http.StatusBadRequest, code: "INVALID_ARGUMENT"},
		{err: fmt.Errorf("register: %w", user.ErrKeyExists), status: http.StatusConflict, code: "KEY_EXISTS"},
		{err: user.ErrNameTaken, status: http.StatusConflict, code: "USER_NAME_TAKEN"},
		{err: errors.New("disk"), status: http.StatusInternalServerError, code: "INTERNAL"},
	} {
		pairings := pairingmocks.NewPairing(t)
		pairings.EXPECT().Pair(mock.Anything, mock.Anything, mock.Anything).Return(nil, tc.err)

		rec := pair(t, pairingHandler(t, pairings, &clock{}), pairRequest, transport.Peer{Address: "203.0.113.7"})

		assert.Equal(t, tc.status, rec.Code, tc.err)
		var got hubloov1.Error
		require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got))
		assert.Equal(t, tc.code, got.GetCode(), tc.err)
		assert.Equal(t, tc.closes, rec.Header().Get("Connection") == "close", tc.err)
	}
}

func TestThePairingRefusesABodyThatIsNotAPairRequest(t *testing.T) {
	handler := pairingHandler(t, pairingmocks.NewPairing(t), &clock{})
	r := httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/pair", bytes.NewReader([]byte("{nope")))
	rec := httptest.NewRecorder()

	handler.ServeHTTP(rec, r)

	assert.Equal(t, http.StatusBadRequest, rec.Code)
	assert.Equal(t, "INVALID_ARGUMENT", errorCode(t, rec))
}

func TestThePairingIsLimitedPerClient(t *testing.T) {
	pairings := pairingmocks.NewPairing(t)
	pairings.EXPECT().Pair(mock.Anything, mock.Anything, mock.Anything).Return(nil, pairing.ErrRefused)
	now := &clock{now: time.Unix(1_764_769_200, 0)}
	handler := pairingHandler(t, pairings, now)
	from := func(address string) int {
		return pair(t, handler, pairRequest, transport.Peer{Address: address}).Code
	}

	for i := range 10 {
		require.Equal(t, http.StatusUnauthorized, from("203.0.113.7"), "request %d", i)
	}
	assert.Equal(t, http.StatusTooManyRequests, from("203.0.113.7"))
	assert.Equal(t, http.StatusUnauthorized, from("198.51.100.1"), "each address its own limit")
	now.advance(30 * time.Second)
	assert.Equal(t, http.StatusTooManyRequests, from("203.0.113.7"), "the requests of the minute still count")
	now.advance(time.Minute)
	assert.Equal(t, http.StatusUnauthorized, from("203.0.113.7"), "half of the previous minute counts")
	now.advance(2 * time.Minute)
	for i := range 10 {
		require.Equal(t, http.StatusUnauthorized, from("203.0.113.7"), "forgotten after two minutes, request %d", i)
	}
}

func TestThePairingCountsAnIPv6NetworkAsOneClient(t *testing.T) {
	pairings := pairingmocks.NewPairing(t)
	pairings.EXPECT().Pair(mock.Anything, mock.Anything, mock.Anything).Return(nil, pairing.ErrRefused)
	handler := pairingHandler(t, pairings, &clock{now: time.Unix(1_764_769_200, 0)})

	for i := range 10 {
		address := "2001:db8:0:7::" + strconv.Itoa(i+1)
		require.Equal(t, http.StatusUnauthorized, pair(t, handler, pairRequest, transport.Peer{Address: address}).Code)
	}

	assert.Equal(t, http.StatusTooManyRequests, pair(t, handler, pairRequest, transport.Peer{Address: "2001:db8:0:7:ffff::1"}).Code)
	assert.Equal(t, http.StatusUnauthorized, pair(t, handler, pairRequest, transport.Peer{Address: "2001:db8:0:8::1"}).Code,
		"another /64")
}

func TestTheLimitOfThePairingCountsAFewClientsAtMost(t *testing.T) {
	pairings := pairingmocks.NewPairing(t)
	pairings.EXPECT().Pair(mock.Anything, mock.Anything, mock.Anything).Return(nil, pairing.ErrRefused)
	now := &clock{now: time.Unix(1_764_769_200, 0)}
	handler := pairingHandler(t, pairings, now)
	for i := range api.MaxLimited {
		pair(t, handler, pairRequest, transport.Peer{Address: "10." + strconv.Itoa(i/65536) + "." + strconv.Itoa(i/256%256) + "." + strconv.Itoa(i%256)})
	}

	assert.Equal(t, http.StatusTooManyRequests, pair(t, handler, pairRequest, transport.Peer{Address: "198.51.100.1"}).Code,
		"a client past the count is refused")
	assert.Equal(t, http.StatusUnauthorized, pair(t, handler, pairRequest, transport.Peer{Address: "10.0.0.0"}).Code,
		"a client counted goes on")
	now.advance(2 * time.Minute)
	assert.Equal(t, http.StatusUnauthorized, pair(t, handler, pairRequest, transport.Peer{Address: "198.51.100.1"}).Code)
}

// countingBody is a body of size bytes that counts what was read of it.
type countingBody struct {
	size, read int
}

func (b *countingBody) Read(p []byte) (int, error) {
	if b.read >= b.size {
		return 0, io.EOF
	}
	n := min(len(p), b.size-b.read)
	b.read += n
	return n, nil
}

// stalledBody is a body that never sends a byte, as a client that declared a large body and sends
// it slowly; it counts the reads tried.
type stalledBody struct {
	reads atomic.Int32
	done  chan struct{}
}

func (b *stalledBody) Read([]byte) (int, error) {
	b.reads.Add(1)
	<-b.done
	return 0, io.EOF
}

func TestThePairingReadsAFewKiBOfItsBodyAtMost(t *testing.T) {
	handler := pairingHandler(t, pairingmocks.NewPairing(t), &clock{})
	body := &countingBody{size: 16 << 20}
	r := httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/pair", body)
	r.ContentLength = -1
	rec := httptest.NewRecorder()

	handler.ServeHTTP(rec, r)

	assert.Equal(t, http.StatusRequestEntityTooLarge, rec.Code)
	assert.Equal(t, "PAYLOAD_TOO_LARGE", errorCode(t, rec))
	assert.Less(t, body.read, 128<<10, "read no further than the cap of the pairing")
}

func TestThePairingRefusesABodyDeclaredTooLargeWithoutReadingIt(t *testing.T) {
	for name, pending := range map[string]bool{"a code pending": true, "no code pending": false} {
		pairings := pairingmocks.NewPairing(t)
		pairings.EXPECT().Pending().Return(pending)
		handler := api.NewNetworkHandlerAt(signedIdentity{}, pairings, generations(t), &recorder{}, zerolog.Nop(), (&clock{}).Now)
		body := &stalledBody{done: make(chan struct{})}
		t.Cleanup(func() { close(body.done) })
		r := httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/pair", body)
		r.ContentLength = 20 << 20
		rec := httptest.NewRecorder()
		answered := make(chan struct{})

		go func() {
			defer close(answered)
			handler.ServeHTTP(rec, r)
		}()

		select {
		case <-answered:
		case <-time.After(10 * time.Second):
			t.Fatalf("%s: the pairing waited for a body it refuses", name)
		}
		want := map[bool]int{true: http.StatusRequestEntityTooLarge, false: http.StatusUnauthorized}[pending]
		assert.Equal(t, want, rec.Code, name)
		assert.Zero(t, body.reads.Load(), "%s: nothing read", name)
	}
}

// stallAfterHeaders sends server the headers of a pairing that declares a body of size bytes, sends
// none of it, and returns the answer.
func stallAfterHeaders(t *testing.T, server *httptest.Server, size int) *http.Response {
	t.Helper()
	conn, err := (&net.Dialer{}).DialContext(t.Context(), "tcp", server.Listener.Addr().String())
	require.NoError(t, err)
	t.Cleanup(func() { _ = conn.Close() })
	_, err = fmt.Fprintf(conn, "POST /v1/pair HTTP/1.1\r\nHost: hubloo\r\nContent-Length: %d\r\n\r\n", size)
	require.NoError(t, err)
	// Only guards against a hang: an answer that waits for the body never comes.
	require.NoError(t, conn.SetReadDeadline(time.Now().Add(10*time.Second)))
	res, err := http.ReadResponse(bufio.NewReader(conn), nil)
	require.NoError(t, err, "no answer without the body")
	t.Cleanup(func() { _ = res.Body.Close() })
	return res
}

func TestThePairingAnswersARefusalWithoutWaitingForTheBody(t *testing.T) {
	for name, tc := range map[string]struct {
		pending bool
		// refused is how many pairings the client had refused before.
		refused int
		status  int
	}{
		"too large":       {pending: true, status: http.StatusRequestEntityTooLarge},
		"no code pending": {pending: false, status: http.StatusUnauthorized},
		"too many":        {pending: true, refused: 10, status: http.StatusTooManyRequests},
	} {
		t.Run(name, func(t *testing.T) {
			pairings := pairingmocks.NewPairing(t)
			pairings.EXPECT().Pending().Return(tc.pending)
			if tc.refused > 0 {
				pairings.EXPECT().Pair(mock.Anything, mock.Anything, mock.Anything).Return(nil, pairing.ErrRefused).Times(tc.refused)
			}
			handler := api.NewNetworkHandlerAt(signedIdentity{}, pairings, generations(t), &recorder{}, zerolog.Nop(), (&clock{}).Now)
			for range tc.refused {
				require.Equal(t, http.StatusUnauthorized, pair(t, handler, pairRequest, transport.Peer{}).Code)
			}
			server := httptest.NewServer(handler)
			t.Cleanup(server.Close)

			// Larger than the pairing takes, smaller than what Go's server reads of a body left
			// unread before it answers.
			res := stallAfterHeaders(t, server, 128<<10)

			assert.Equal(t, tc.status, res.StatusCode)
			assert.True(t, res.Close, "the connection closes")
		})
	}
}

func TestThePairingRefusesALargeBody(t *testing.T) {
	handler := pairingHandler(t, pairingmocks.NewPairing(t), &clock{})
	large := bytes.Repeat([]byte{'x'}, 64<<10+1)

	for name, r := range map[string]*http.Request{
		"read":     httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/pair", bytes.NewReader(large)),
		"declared": httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/pair", bytes.NewReader(nil)),
	} {
		if name == "declared" {
			r.ContentLength = int64(len(large))
		} else {
			r.ContentLength = -1
		}
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, r)

		assert.Equal(t, http.StatusRequestEntityTooLarge, rec.Code, name)
		assert.Equal(t, "close", rec.Header().Get("Connection"), name)
	}
}
