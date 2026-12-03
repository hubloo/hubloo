package stream

import (
	"container/list"
	"context"
	"errors"
	"sync/atomic"
	"time"
	"unicode/utf8"

	"github.com/coder/websocket"
	"github.com/rs/zerolog"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/bus"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// closeError ends a connection with a close status and a stable reason.
type closeError struct {
	status websocket.StatusCode
	reason string
}

func (e *closeError) Error() string {
	return e.reason
}

var (
	errInternal   = &closeError{status: websocket.StatusInternalError, reason: "INTERNAL"}
	errNotBinary  = &closeError{status: websocket.StatusUnsupportedData, reason: "BINARY_FRAMES_ONLY"}
	errBadFrame   = &closeError{status: websocket.StatusUnsupportedData, reason: "BAD_FRAME"}
	errFellBehind = &closeError{status: websocket.StatusTryAgainLater, reason: bus.ErrOverflow.Error()}
	errFlooded    = &closeError{status: websocket.StatusPolicyViolation, reason: "TOO_MANY_FRAMES"}
)

// incomingFrames is how many frames of the client wait while the connection replays or writes. A
// client sends a Subscribe and a Ping now and then; more than this waiting is a client gone wrong.
const incomingFrames = 16

// connection is the stream of one client. Only its serving goroutine writes frames and touches sub,
// lastSent and fingerprinting.
type connection struct {
	stream *stream
	ws     *websocket.Conn
	userID string
	// began is the generation of the stream when the connection began, before its user was
	// resolved.
	began uint64
	// challenge is the challenge the client sent to have the service prove itself in the Hello;
	// nil for none.
	challenge []byte
	log       zerolog.Logger
	// sub receives the live frames once the client has subscribed.
	sub bus.Subscription
	// lastSent is the sequence of the last durable event the client has.
	lastSent int64
	// lastRead is when a frame of the client last arrived, in Unix nanoseconds: proof that it lives.
	lastRead atomic.Int64
	// known holds the length of the text of the items in the last durable event the client has of
	// each, to drop or trim the text deltas it already holds.
	known textLengths
	// fingerprinting is set while a fingerprint is read for a ping, off the serving goroutine,
	// which fingerprints receives once read.
	fingerprinting bool
	fingerprints   chan fingerprinted
}

// fingerprinted is a fingerprint read for the ping of nonce, or why it could not be.
type fingerprinted struct {
	nonce       int64
	fingerprint *hubloov1.StateFingerprint
	err         error
}

// serve runs the connection until the client leaves, dies, breaks the protocol or the service
// stops, then closes it with the reason.
func (c *connection) serve(parent context.Context) {
	ctx, cancel := context.WithCancelCause(parent)
	defer cancel(nil)
	stopWatch := context.AfterFunc(c.stream.stopped, func() { cancel(errStopped) })
	defer stopWatch()
	c.stream.track(c, cancel)
	defer c.stream.untrack(c)
	defer c.unsubscribe()

	incoming := make(chan *hubloov1.ClientFrame, incomingFrames)
	go c.read(ctx, incoming, cancel)
	go c.keepAlive(ctx, cancel)
	c.close(c.run(ctx, incoming))
}

// run opens the stream with Hello, which proves the service when the client sent a challenge, then
// answers the client and forwards the frames of the user.
func (c *connection) run(ctx context.Context, incoming <-chan *hubloov1.ClientFrame) error {
	cursor, err := c.stream.source.Cursor(ctx, c.userID)
	if err != nil {
		return c.failed(ctx, err, "read the cursor of the user")
	}
	self, err := c.stream.machines.Get(ctx)
	if err != nil {
		return c.failed(ctx, err, "read the machine")
	}
	hello := &hubloov1.Hello{Machine: self, Cursor: cursor}
	if c.challenge != nil {
		if hello.ServerProof, err = c.stream.machines.Prove(ctx, c.challenge); err != nil {
			return c.failed(ctx, err, "prove the service")
		}
	}
	if err := c.send(ctx, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Hello{Hello: hello}}); err != nil {
		return err
	}
	for {
		var frames <-chan *hubloov1.ServerFrame
		if c.sub != nil {
			frames = c.sub.Frames()
		}
		select {
		case <-ctx.Done():
			return context.Cause(ctx) //nolint:wrapcheck // the cause is a reason of this package, or the end of the request
		case frame := <-incoming:
			if err := c.handle(ctx, frame); err != nil {
				return err
			}
		case read := <-c.fingerprints:
			if err := c.answerFingerprint(ctx, read); err != nil {
				return err
			}
		case frame, open := <-frames:
			if !open {
				c.log.Warn().Err(c.sub.Err()).Msg("drop a client that fell behind")
				return errFellBehind
			}
			if err := c.forward(ctx, frame); err != nil {
				return err
			}
		}
	}
}

// handle answers a frame of the client. Frames this version does not know are ignored, so that a
// newer app can talk to it.
func (c *connection) handle(ctx context.Context, frame *hubloov1.ClientFrame) error {
	switch f := frame.GetFrame().(type) {
	case *hubloov1.ClientFrame_Ping:
		return c.pong(ctx, f.Ping)
	case *hubloov1.ClientFrame_Subscribe:
		return c.subscribe(ctx, f.Subscribe.GetAfter())
	default:
		return nil
	}
}

// pong answers a ping. One that asks for the fingerprint of the state gets only the cursor when the
// client is not there yet, since it compares nothing then; at its cursor, the fingerprint is read
// off the serving goroutine, which keeps forwarding frames meanwhile, and answered once read. A ping
// that asks while a fingerprint is read gets none.
func (c *connection) pong(ctx context.Context, ping *hubloov1.Ping) error {
	pong := &hubloov1.Pong{Nonce: ping.GetNonce()}
	if !ping.GetFingerprint() || c.fingerprinting {
		return c.sendPong(ctx, pong)
	}
	cursor, err := c.stream.source.Cursor(ctx, c.userID)
	if err != nil {
		return c.answerFingerprint(ctx, fingerprinted{nonce: ping.GetNonce(), err: err})
	}
	if cursor != c.lastSent {
		pong.Fingerprint = &hubloov1.StateFingerprint{Cursor: cursor}
		return c.sendPong(ctx, pong)
	}
	c.fingerprinting = true
	go func() {
		fingerprint, err := c.stream.state.Fingerprint(ctx, c.userID)
		c.fingerprints <- fingerprinted{nonce: ping.GetNonce(), fingerprint: fingerprint, err: err}
	}()
	return nil
}

// answerFingerprint answers the ping of read with its fingerprint. A fingerprint that cannot be
// read is left out rather than ending the connection: the app checks again at a later ping.
func (c *connection) answerFingerprint(ctx context.Context, read fingerprinted) error {
	c.fingerprinting = false
	pong := &hubloov1.Pong{Nonce: read.nonce}
	switch {
	case read.err == nil:
		pong.Fingerprint = read.fingerprint
	case ctx.Err() != nil:
		return context.Cause(ctx) //nolint:wrapcheck // the cause is a reason of this package, or the end of the request
	default:
		c.log.Error().Err(read.err).Msg("read the fingerprint of the state")
	}
	return c.sendPong(ctx, pong)
}

func (c *connection) sendPong(ctx context.Context, pong *hubloov1.Pong) error {
	return c.send(ctx, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Pong{Pong: pong}})
}

// subscribe listens to the bus before reading the journal, so that an event journaled during the
// replay arrives through one or the other, and replays the events after after; 0 replays them all.
func (c *connection) subscribe(ctx context.Context, after int64) error {
	c.unsubscribe()
	c.sub = c.stream.bus.Subscribe(c.userID)
	cursor, err := c.stream.source.Cursor(ctx, c.userID)
	if err != nil {
		return c.failed(ctx, err, "read the cursor of the user")
	}
	switch {
	case after > cursor:
		return c.resync(ctx, ReasonAhead)
	case cursor-after > c.stream.opts.MaxReplay:
		return c.resync(ctx, ReasonTooFar)
	}
	c.lastSent = after
	kept, err := c.replay(ctx)
	if err != nil || !kept {
		return err
	}
	if c.lastSent < cursor {
		return c.resync(ctx, ReasonPruned)
	}
	return nil
}

// replay sends the journaled events after lastSent, page by page. It answers false, after telling
// the client to resync, when the journal no longer holds the next event the client needs.
func (c *connection) replay(ctx context.Context) (bool, error) {
	for first := true; ; first = false {
		if ctx.Err() != nil {
			return false, context.Cause(ctx) //nolint:wrapcheck // the cause is a reason of this package, or the end of the request
		}
		events, err := c.stream.source.After(ctx, c.userID, c.lastSent, c.stream.opts.PageSize)
		if err != nil {
			return false, c.failed(ctx, err, "read the events of the user")
		}
		if first && len(events) > 0 && events[0].GetSeq() > c.lastSent+1 {
			return false, c.resync(ctx, ReasonPruned)
		}
		for _, event := range events {
			if event.GetSeq() <= c.lastSent {
				continue
			}
			if err := c.send(ctx, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: event}}); err != nil {
				return false, err
			}
			c.sent(event)
		}
		if len(events) < c.stream.opts.PageSize {
			return true, nil
		}
	}
}

// forward sends a live frame of the bus. A durable event the client already has is skipped; one
// that skips ahead, because another was published out of order, first brings the missing ones from
// the journal. A text delta is placed against what the client has of its item.
func (c *connection) forward(ctx context.Context, frame *hubloov1.ServerFrame) error {
	if delta := frame.GetLive().GetTextDelta(); delta != nil {
		placed, keep := c.place(frame, delta)
		if !keep {
			return nil
		}
		frame = placed
	}
	if event := frame.GetEvent(); event != nil {
		if event.GetSeq() > c.lastSent+1 {
			kept, err := c.replay(ctx)
			if err != nil || !kept {
				return err
			}
		}
		if event.GetSeq() <= c.lastSent {
			return nil
		}
		if err := c.send(ctx, frame); err != nil {
			return err
		}
		c.sent(event)
		return nil
	}
	return c.send(ctx, frame)
}

// sent records that the client has event.
func (c *connection) sent(event *hubloov1.Event) {
	c.lastSent = event.GetSeq()
	if text, ok := itemText(event.GetItem()); ok {
		c.known.set(event.GetItem().GetId(), int64(len(text)))
	}
}

// place applies the rule of TextDelta to a delta, against the text the client has of its item from
// the durable events sent: a delta it holds entirely is dropped, one it holds in part is trimmed to
// the rest. A delta past that text is forwarded as is: the client waits for the durable event. So is
// a delta whose cut would split a character, a delta and a text that disagree: the client applies
// the same rule to the text it holds.
func (c *connection) place(frame *hubloov1.ServerFrame, delta *hubloov1.TextDelta) (*hubloov1.ServerFrame, bool) {
	known, ok := c.known.get(delta.GetItemId())
	if !ok || delta.GetOffset() >= known {
		return frame, true
	}
	if delta.GetOffset()+int64(len(delta.GetText())) <= known {
		return nil, false
	}
	cut := known - delta.GetOffset()
	if !utf8.RuneStart(delta.GetText()[cut]) {
		return frame, true
	}
	// The frame is shared with the other subscribers of the bus: the trimmed delta is a copy.
	return &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Live{Live: &hubloov1.LiveEvent{
		SessionId: frame.GetLive().GetSessionId(),
		Change: &hubloov1.LiveEvent_TextDelta{TextDelta: &hubloov1.TextDelta{
			ItemId: delta.GetItemId(),
			Text:   delta.GetText()[cut:],
			Offset: known,
		}},
	}}}, true
}

// itemText returns the text of item that text deltas append to, when it has one.
func itemText(item *hubloov1.Item) (string, bool) {
	switch content := item.GetContent().(type) {
	case *hubloov1.Item_AgentText:
		return content.AgentText.GetText(), true
	case *hubloov1.Item_Plan:
		return content.Plan.GetText(), true
	default:
		return "", false
	}
}

// failed turns an error of the journal or the machine into the end of the connection: its own
// reason when the client left or the service stops meanwhile, an internal error otherwise.
func (c *connection) failed(ctx context.Context, err error, msg string) error {
	if ctx.Err() != nil {
		return context.Cause(ctx) //nolint:wrapcheck // the cause is a reason of this package, or the end of the request
	}
	c.log.Error().Err(err).Msg(msg)
	return errInternal
}

// resync tells the client to reload its sessions and stops the live frames until it subscribes
// again.
func (c *connection) resync(ctx context.Context, reason string) error {
	c.unsubscribe()
	return c.send(ctx, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Resync{
		Resync: &hubloov1.Resync{Reason: reason},
	}})
}

func (c *connection) unsubscribe() {
	if c.sub != nil {
		c.sub.Close()
		c.sub = nil
	}
}

// send writes one frame. The write outlives the cancellation of ctx, since cancelling a write
// closes the socket before the close frame could tell the client why; WriteTimeout bounds it.
func (c *connection) send(ctx context.Context, frame *hubloov1.ServerFrame) error {
	data, err := proto.Marshal(frame)
	if err != nil {
		c.log.Error().Err(err).Msg("encode a frame")
		return errInternal
	}
	writeCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), c.stream.opts.WriteTimeout)
	defer cancel()
	if err := c.ws.Write(writeCtx, websocket.MessageBinary, data); err != nil {
		c.log.Debug().Err(err).Msg("write a frame")
		return errClientGone
	}
	return nil
}

// read hands the frames of the client to incoming until it leaves or breaks the protocol. It never
// waits for the connection to take a frame: the pongs of the client are only seen while it reads,
// so a long replay must not stop it. Its reads outlive ctx for the same reason as the writes;
// closing the connection ends them.
func (c *connection) read(ctx context.Context, incoming chan<- *hubloov1.ClientFrame, cancel context.CancelCauseFunc) {
	readCtx := context.WithoutCancel(ctx)
	for {
		typ, data, err := c.ws.Read(readCtx)
		if err != nil {
			cancel(errClientGone)
			return
		}
		c.lastRead.Store(time.Now().UnixNano())
		if typ != websocket.MessageBinary {
			cancel(errNotBinary)
			return
		}
		frame := &hubloov1.ClientFrame{}
		if err := proto.Unmarshal(data, frame); err != nil {
			cancel(errBadFrame)
			return
		}
		select {
		case incoming <- frame:
		default:
			cancel(errFlooded)
			return
		}
	}
}

// keepAlive ends the connection when the client shows no sign of life: no frame in the last
// PingInterval and no pong within PingTimeout of a ping.
func (c *connection) keepAlive(ctx context.Context, cancel context.CancelCauseFunc) {
	ticker := time.NewTicker(c.stream.opts.PingInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if c.readSince(time.Now().Add(-c.stream.opts.PingInterval)) {
				continue
			}
			started := time.Now()
			pingCtx, done := context.WithTimeout(context.WithoutCancel(ctx), c.stream.opts.PingTimeout)
			err := c.ws.Ping(pingCtx)
			done()
			if err != nil && !c.readSince(started) {
				cancel(errDead)
				return
			}
		}
	}
}

// readSince tells whether a frame of the client arrived after t.
func (c *connection) readSince(t time.Time) bool {
	return c.lastRead.Load() > t.UnixNano()
}

// close ends the connection with the reason err gives; a client gone or dead gets no close frame.
func (c *connection) close(err error) {
	var ce *closeError
	switch {
	case errors.As(err, &ce):
		_ = c.ws.Close(ce.status, ce.reason)
	case errors.Is(err, errStopped):
		_ = c.ws.Close(websocket.StatusGoingAway, errStopped.Error())
	case errors.Is(err, errDisconnected):
		_ = c.ws.Close(websocket.StatusPolicyViolation, errDisconnected.Error())
	default:
		c.log.Debug().Err(err).Msg("drop a stream")
		_ = c.ws.CloseNow()
	}
}

// knownItems is how many items a connection remembers the text of. The deltas of an item trail its
// durable events by the frames buffered in between, far fewer items than this.
const knownItems = 1024

// textLengths maps the last knownItems items used to the length of their text, forgetting the
// least recently used first.
type textLengths struct {
	entries map[string]*list.Element
	order   list.List
}

// textLength is an entry of textLengths.
type textLength struct {
	itemID string
	length int64
}

func (l *textLengths) set(itemID string, length int64) {
	if element, ok := l.entries[itemID]; ok {
		element.Value.(*textLength).length = length //nolint:forcetypeassert // the list holds only *textLength
		l.order.MoveToFront(element)
		return
	}
	if l.entries == nil {
		l.entries = make(map[string]*list.Element, knownItems)
	}
	if l.order.Len() == knownItems {
		oldest := l.order.Back()
		delete(l.entries, oldest.Value.(*textLength).itemID) //nolint:forcetypeassert // the list holds only *textLength
		l.order.Remove(oldest)
	}
	l.entries[itemID] = l.order.PushFront(&textLength{itemID: itemID, length: length})
}

func (l *textLengths) get(itemID string) (int64, bool) {
	element, ok := l.entries[itemID]
	if !ok {
		return 0, false
	}
	l.order.MoveToFront(element)
	return element.Value.(*textLength).length, true //nolint:forcetypeassert // the list holds only *textLength
}
