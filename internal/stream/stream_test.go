package stream_test

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/bus/memory"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/machine/mocks"
	"github.com/hubloo/hubloo/internal/stream"
	"github.com/hubloo/hubloo/internal/stream/streamtest"
)

var studio = &hubloov1.Machine{Id: "mch_01", Name: "studio", Os: "darwin", Arch: "arm64", Version: "dev", ApiVersions: []string{"v1"}}

// headerIdentity takes the user from a header, so that one server serves several users.
type headerIdentity struct{}

func (headerIdentity) UserID(r *http.Request) (string, error) {
	switch userID := r.Header.Get("X-User"); userID {
	case "":
		return "", identity.ErrUnauthenticated
	case "broken":
		return "", errors.New("disk")
	case "large":
		return "", identity.ErrBodyTooLarge
	default:
		return userID, nil
	}
}

// fixture is a stream served over HTTP with its journal and its bus.
type fixture struct {
	t      *testing.T
	source *streamtest.Source
	bus    bus.Bus
	stream stream.Stream
	server *httptest.Server
}

type setup struct {
	opts     func(*stream.Options)
	bus      bus.Bus
	machines machine.MachineService
}

func serve(t *testing.T, s setup) *fixture {
	t.Helper()
	opts := stream.DefaultOptions()
	opts.PageSize = 100
	if s.opts != nil {
		s.opts(&opts)
	}
	if s.bus == nil {
		s.bus = memory.New(4096)
	}
	if s.machines == nil {
		machines := mocks.NewMachineService(t)
		machines.EXPECT().Get(mock.Anything).Return(studio, nil).Maybe()
		s.machines = machines
	}
	f := &fixture{t: t, source: streamtest.NewSource(), bus: s.bus}
	f.stream = stream.NewStreamWithOptions(headerIdentity{}, f.bus, f.source, f.source, s.machines, zerolog.Nop(), opts)
	f.server = httptest.NewServer(f.stream)
	t.Cleanup(func() {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		assert.NoError(t, f.stream.Shutdown(ctx))
		f.server.Close()
	})
	return f
}

// journal appends n events of the user to the journal and publishes them, as the journal of the
// service does.
func (f *fixture) journal(userID string, n int) {
	for range n {
		event := f.source.Append(userID)
		f.bus.Publish(userID, eventFrame(event))
	}
}

func eventFrame(event *hubloov1.Event) *hubloov1.ServerFrame {
	return &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: event}}
}

func liveFrame(sessionID string) *hubloov1.ServerFrame {
	return &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Live{Live: &hubloov1.LiveEvent{SessionId: sessionID}}}
}

// client is one connection of a user to the stream.
type client struct {
	t  *testing.T
	ws *websocket.Conn
}

func (f *fixture) dial(userID string) *client {
	f.t.Helper()
	ws, resp, err := websocket.Dial(f.t.Context(), "ws"+strings.TrimPrefix(f.server.URL, "http"), &websocket.DialOptions{
		HTTPHeader: http.Header{"X-User": []string{userID}},
	})
	require.NoError(f.t, err)
	if resp.Body != nil {
		_ = resp.Body.Close()
	}
	ws.SetReadLimit(1 << 20)
	f.t.Cleanup(func() { _ = ws.CloseNow() })
	return &client{t: f.t, ws: ws}
}

// connect dials and reads the Hello.
func (f *fixture) connect(userID string) (*client, *hubloov1.Hello) {
	f.t.Helper()
	c := f.dial(userID)
	hello := c.next().GetHello()
	require.NotNil(f.t, hello, "the stream opens with Hello")
	return c, hello
}

func (c *client) write(frame *hubloov1.ClientFrame) {
	c.t.Helper()
	data, err := proto.Marshal(frame)
	require.NoError(c.t, err)
	require.NoError(c.t, c.ws.Write(c.t.Context(), websocket.MessageBinary, data))
}

func (c *client) subscribe(after int64) {
	c.t.Helper()
	c.write(&hubloov1.ClientFrame{Frame: &hubloov1.ClientFrame_Subscribe{Subscribe: &hubloov1.Subscribe{After: after}}})
}

func (c *client) ping(nonce int64) {
	c.t.Helper()
	c.write(&hubloov1.ClientFrame{Frame: &hubloov1.ClientFrame_Ping{Ping: &hubloov1.Ping{Nonce: nonce}}})
}

func (c *client) read() (*hubloov1.ServerFrame, error) {
	ctx, cancel := context.WithTimeout(c.t.Context(), 5*time.Second)
	defer cancel()
	typ, data, err := c.ws.Read(ctx)
	if err != nil {
		return nil, err
	}
	if typ != websocket.MessageBinary {
		return nil, errors.New("a text message")
	}
	frame := &hubloov1.ServerFrame{}
	return frame, proto.Unmarshal(data, frame)
}

func (c *client) next() *hubloov1.ServerFrame {
	c.t.Helper()
	frame, err := c.read()
	require.NoError(c.t, err)
	return frame
}

// events reads n frames, which must all be durable events, and returns their sequences.
func (c *client) events(n int) []int64 {
	c.t.Helper()
	seqs := make([]int64, 0, n)
	for range n {
		frame := c.next()
		require.NotNil(c.t, frame.GetEvent(), "an event, got %v", frame)
		seqs = append(seqs, frame.GetEvent().GetSeq())
	}
	return seqs
}

// quiet checks that nothing but the Pong of a ping comes next: no frame was left to send.
func (c *client) quiet() {
	c.t.Helper()
	c.ping(99)
	assert.Equal(c.t, int64(99), c.next().GetPong().GetNonce())
}

// closed reads until the connection ends and returns the close error.
func (c *client) closed() error {
	c.t.Helper()
	for {
		if _, err := c.read(); err != nil {
			return err
		}
	}
}

func span(from, to int64) []int64 {
	out := make([]int64, 0, to-from+1)
	for seq := from; seq <= to; seq++ {
		out = append(out, seq)
	}
	return out
}

func requireClose(t *testing.T, err error, status websocket.StatusCode, reason string) {
	t.Helper()
	var ce websocket.CloseError
	require.ErrorAs(t, err, &ce)
	assert.Equal(t, status, ce.Code)
	assert.Equal(t, reason, ce.Reason)
}

func TestHelloNamesTheMachineAndTheCursorOfTheUser(t *testing.T) {
	f := serve(t, setup{})
	f.journal("usr_a", 3)

	_, hello := f.connect("usr_a")

	assert.True(t, proto.Equal(studio, hello.GetMachine()))
	assert.Equal(t, int64(3), hello.GetCursor())
}

func TestReplaysThenGoesLiveWithoutGapOrDuplicate(t *testing.T) {
	f := serve(t, setup{})
	f.journal("usr_a", 1200)
	c, _ := f.connect("usr_a")
	var wg sync.WaitGroup
	start := make(chan struct{})
	for range 4 {
		wg.Go(func() {
			<-start
			for i := range 100 {
				// The journal numbers the events and publishes them one at a time, as the
				// journal of the service does; live frames are interleaved.
				f.journal("usr_a", 1)
				if i%10 == 0 {
					f.bus.Publish("usr_a", liveFrame("ses_01"))
				}
			}
		})
	}

	close(start)
	c.subscribe(10)
	var seqs []int64
	for len(seqs) < 1590 {
		frame := c.next()
		if event := frame.GetEvent(); event != nil {
			seqs = append(seqs, event.GetSeq())
			continue
		}
		require.NotNil(t, frame.GetLive())
	}
	wg.Wait()

	assert.Equal(t, span(11, 1600), seqs)
	c.ping(99)
	for {
		// Only the live frames published last may still come before the Pong: no duplicate.
		frame := c.next()
		if frame.GetPong() != nil {
			break
		}
		require.NotNil(t, frame.GetLive(), "a duplicate event")
	}
}

func TestSubscribingFromZeroReplaysFromTheFirstEvent(t *testing.T) {
	f := serve(t, setup{})
	f.journal("usr_a", 5)
	c, _ := f.connect("usr_a")

	c.subscribe(0)
	assert.Equal(t, span(1, 5), c.events(5))
	f.journal("usr_a", 2)

	assert.Equal(t, []int64{6, 7}, c.events(2))
}

func TestSubscribingFromZeroResyncsWhenTheUserHasTooManyEvents(t *testing.T) {
	f := serve(t, setup{opts: func(o *stream.Options) { o.MaxReplay = 10 }})
	f.journal("usr_a", 11)
	c, _ := f.connect("usr_a")

	c.subscribe(0)

	assert.Equal(t, stream.ReasonTooFar, c.next().GetResync().GetReason())
}

func TestFillsAnEventPublishedOutOfOrderFromTheJournal(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")
	c.subscribe(0)
	c.quiet()

	first, second := f.source.Append("usr_a"), f.source.Append("usr_a")
	f.bus.Publish("usr_a", eventFrame(second))
	f.bus.Publish("usr_a", eventFrame(first))

	assert.Equal(t, []int64{1, 2}, c.events(2))
	c.quiet()
}

func TestForwardsAnEventStillMissingFromTheJournal(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")
	c.subscribe(0)
	c.quiet()

	f.bus.Publish("usr_a", eventFrame(&hubloov1.Event{Seq: 3}))

	assert.Equal(t, []int64{3}, c.events(1))
}

// delta is the frame of text appended at offset to the text of the item itm_1.
func delta(offset int64, text string) *hubloov1.ServerFrame {
	return &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Live{Live: &hubloov1.LiveEvent{
		SessionId: "ses_01",
		Change:    &hubloov1.LiveEvent_TextDelta{TextDelta: &hubloov1.TextDelta{ItemId: "itm_1", Text: text, Offset: offset}},
	}}}
}

// agentText is the item itm_1 with text.
func agentText(text string) *hubloov1.Item {
	return &hubloov1.Item{Id: "itm_1", SessionId: "ses_01", Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: text}}}
}

// nextDelta reads the next frame, which must be a text delta, and returns its offset and text.
func (c *client) nextDelta() (int64, string) {
	c.t.Helper()
	got := c.next().GetLive().GetTextDelta()
	require.NotNil(c.t, got, "a text delta")
	return got.GetOffset(), got.GetText()
}

func pair(offset int64, text string) []any { return []any{offset, text} }

func TestForwardsTheDeltasOfAnItemInProgress(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")
	c.subscribe(0)
	c.quiet()

	f.bus.Publish("usr_a", eventFrame(f.source.AppendItem("usr_a", agentText(""))))
	f.bus.Publish("usr_a", delta(0, "hel"))
	f.bus.Publish("usr_a", delta(3, "lo"))
	f.bus.Publish("usr_a", eventFrame(f.source.AppendItem("usr_a", agentText("hello"))))
	f.bus.Publish("usr_a", delta(3, "lo"))
	f.bus.Publish("usr_a", delta(5, " world"))
	f.bus.Publish("usr_a", delta(20, "later"))

	assert.Empty(t, c.next().GetEvent().GetItem().GetAgentText().GetText())
	assert.Equal(t, pair(0, "hel"), pair(c.nextDelta()))
	assert.Equal(t, pair(3, "lo"), pair(c.nextDelta()))
	assert.Equal(t, "hello", c.next().GetEvent().GetItem().GetAgentText().GetText())
	assert.Equal(t, pair(5, " world"), pair(c.nextDelta()), "the delta the client holds is dropped")
	assert.Equal(t, pair(20, "later"), pair(c.nextDelta()), "a delta past the text is forwarded as is")
	c.quiet()
}

// notifyingBus tells when the stream has subscribed.
type notifyingBus struct {
	bus.Bus
	subscribed chan struct{}
}

func (n notifyingBus) Subscribe(userID string) bus.Subscription {
	sub := n.Bus.Subscribe(userID)
	close(n.subscribed)
	return sub
}

func TestDropsTheDeltasTheReplayAlreadySent(t *testing.T) {
	b := notifyingBus{Bus: memory.New(64), subscribed: make(chan struct{})}
	f := serve(t, setup{bus: b})
	f.source.AppendItem("usr_a", agentText("hello"))
	f.source.SlowAfter(50 * time.Millisecond)
	c, _ := f.connect("usr_a")

	c.subscribe(0)
	<-b.subscribed
	// Buffered on the bus while the replay sends the item, as a runner still flushing its text.
	b.Publish("usr_a", delta(0, "hel"))
	b.Publish("usr_a", delta(3, "lo"))
	b.Publish("usr_a", delta(5, "!"))

	assert.Equal(t, "itm_1", c.next().GetEvent().GetItem().GetId())
	assert.Equal(t, pair(5, "!"), pair(c.nextDelta()))
	c.quiet()
}

func TestForwardsUntrimmedADeltaWhoseCutWouldSplitACharacter(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")
	c.subscribe(0)
	c.quiet()

	// The client has two bytes; the third byte of "aéz" is the second byte of é.
	f.bus.Publish("usr_a", eventFrame(f.source.AppendItem("usr_a", agentText("ab"))))
	f.bus.Publish("usr_a", delta(0, "aéz"))

	require.NotNil(t, c.next().GetEvent())
	assert.Equal(t, pair(0, "aéz"), pair(c.nextDelta()))
	c.quiet()
}

func TestTrimsADeltaThatOverlapsTheTextTheClientHas(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")
	c.subscribe(0)
	c.quiet()

	// "hé" is three bytes of UTF-8: the offsets count bytes.
	f.bus.Publish("usr_a", eventFrame(f.source.AppendItem("usr_a", agentText("hé"))))
	overlapping := delta(0, "héllo")
	f.bus.Publish("usr_a", overlapping)

	require.NotNil(t, c.next().GetEvent())
	assert.Equal(t, pair(3, "llo"), pair(c.nextDelta()))
	assert.Equal(t, "héllo", overlapping.GetLive().GetTextDelta().GetText(), "the shared frame is left as published")
	c.quiet()
}

func TestResyncsAClientAheadOfTheJournal(t *testing.T) {
	f := serve(t, setup{})
	f.journal("usr_a", 2)
	c, _ := f.connect("usr_a")

	c.subscribe(9)

	assert.Equal(t, stream.ReasonAhead, c.next().GetResync().GetReason())
}

func TestResyncsAClientTooFarBehind(t *testing.T) {
	f := serve(t, setup{opts: func(o *stream.Options) { o.MaxReplay = 10 }})
	f.journal("usr_a", 20)
	c, _ := f.connect("usr_a")

	c.subscribe(5)

	assert.Equal(t, stream.ReasonTooFar, c.next().GetResync().GetReason())
}

func TestResyncsAClientWhoseEventsArePrunedThenServesItsNewSubscription(t *testing.T) {
	f := serve(t, setup{})
	f.journal("usr_a", 10)
	f.source.Prune("usr_a", 6)
	c, _ := f.connect("usr_a")

	c.subscribe(3)
	require.Equal(t, stream.ReasonPruned, c.next().GetResync().GetReason())
	f.journal("usr_a", 1)
	c.quiet()
	c.subscribe(8)

	assert.Equal(t, []int64{9, 10, 11}, c.events(3))
}

func TestResyncsWhenTheJournalLostItsLastEvents(t *testing.T) {
	f := serve(t, setup{})
	f.journal("usr_a", 4)
	f.source.Prune("usr_a", 4)
	c, _ := f.connect("usr_a")

	c.subscribe(2)

	assert.Equal(t, stream.ReasonPruned, c.next().GetResync().GetReason())
}

func TestResyncsWhenALiveEventCannotBeFilled(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")
	c.subscribe(0)
	c.quiet()

	f.source.Append("usr_a")
	third := func() *hubloov1.Event { f.source.Append("usr_a"); return f.source.Append("usr_a") }()
	f.source.Prune("usr_a", 1)
	f.bus.Publish("usr_a", eventFrame(third))

	assert.Equal(t, stream.ReasonPruned, c.next().GetResync().GetReason())
	c.quiet()
}

func TestAnswersPingWithPong(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")

	c.ping(7)
	assert.Equal(t, int64(7), c.next().GetPong().GetNonce())
	c.subscribe(0)
	c.ping(8)
	assert.Equal(t, int64(8), c.next().GetPong().GetNonce())
}

func (c *client) pingForFingerprint(nonce int64) *hubloov1.Pong {
	c.t.Helper()
	c.write(&hubloov1.ClientFrame{Frame: &hubloov1.ClientFrame_Ping{Ping: &hubloov1.Ping{Nonce: nonce, Fingerprint: true}}})
	pong := c.next().GetPong()
	require.NotNil(c.t, pong, "a pong")
	require.Equal(c.t, nonce, pong.GetNonce())
	return pong
}

func TestAnswersAPingThatAsksWithTheFingerprintOfTheUser(t *testing.T) {
	f := serve(t, setup{})
	sessions := []*hubloov1.Session{
		{Id: "ses_a", UpdateTime: timestamppb.New(time.Unix(10, 0))},
		{Id: "ses_b", UpdateTime: timestamppb.New(time.Unix(20, 0))},
	}
	f.source.SetSessions("usr_a", sessions...)
	f.source.SetSessions("usr_b", sessions[0])
	f.journal("usr_a", 3)
	c, _ := f.connect("usr_a")
	c.subscribe(0)
	c.events(3)

	pong := c.pingForFingerprint(4)

	assert.Equal(t, int64(3), pong.GetFingerprint().GetCursor())
	assert.Equal(t, stream.SessionsDigest(sessions), pong.GetFingerprint().GetSessions())
	c.ping(5)
	assert.Nil(t, c.next().GetPong().GetFingerprint(), "only a ping that asks gets the fingerprint")
}

func TestAnswersOnlyTheCursorToAClientNotThereYet(t *testing.T) {
	f := serve(t, setup{})
	f.source.SetSessions("usr_a", &hubloov1.Session{Id: "ses_a"})
	f.journal("usr_a", 2)
	c, _ := f.connect("usr_a")

	pong := c.pingForFingerprint(4)

	assert.Equal(t, int64(2), pong.GetFingerprint().GetCursor())
	assert.Empty(t, pong.GetFingerprint().GetSessions())
}

func TestForwardsTheEventsWhileAFingerprintIsRead(t *testing.T) {
	f := serve(t, setup{})
	reading, release := f.source.HoldFingerprint()
	defer release()
	c, _ := f.connect("usr_a")
	c.subscribe(0)
	c.write(&hubloov1.ClientFrame{Frame: &hubloov1.ClientFrame_Ping{Ping: &hubloov1.Ping{Nonce: 1, Fingerprint: true}}})
	select {
	case <-reading:
	case <-time.After(5 * time.Second):
		require.FailNow(t, "the fingerprint is never read")
	}

	f.journal("usr_a", 1)
	assert.Equal(t, []int64{1}, c.events(1))
	again := c.pingForFingerprint(2)
	assert.Nil(t, again.GetFingerprint(), "one fingerprint is read at a time")
	release()

	pong := c.next().GetPong()
	assert.Equal(t, int64(1), pong.GetNonce())
	assert.Equal(t, stream.SessionsDigest(nil), pong.GetFingerprint().GetSessions())
}

func TestAnswersWithoutTheFingerprintWhenTheCursorCannotBeRead(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")
	c.subscribe(0)
	c.quiet()
	f.source.FailCursor(errors.New("disk"))

	pong := c.pingForFingerprint(4)

	assert.Nil(t, pong.GetFingerprint())
	c.quiet()
}

func TestAnswersWithoutTheFingerprintWhenItCannotBeRead(t *testing.T) {
	f := serve(t, setup{})
	f.source.FailFingerprint(errors.New("disk"))
	c, _ := f.connect("usr_a")

	pong := c.pingForFingerprint(4)

	assert.Nil(t, pong.GetFingerprint())
	c.quiet()
}

func TestAnswersAPingSentDuringAReplayLongerThanThePingTimeout(t *testing.T) {
	f := serve(t, setup{opts: func(o *stream.Options) {
		o.PageSize = 10
		o.PingInterval = 20 * time.Millisecond
		o.PingTimeout = 60 * time.Millisecond
	}})
	f.journal("usr_a", 100)
	f.source.SlowAfter(30 * time.Millisecond)
	c, _ := f.connect("usr_a")

	c.subscribe(1)
	seqs := c.events(5)
	c.ping(42)
	pong := false
	for !pong || seqs[len(seqs)-1] < 100 {
		frame := c.next()
		if frame.GetPong() != nil {
			assert.Equal(t, int64(42), frame.GetPong().GetNonce())
			pong = true
			continue
		}
		require.NotNil(t, frame.GetEvent())
		seqs = append(seqs, frame.GetEvent().GetSeq())
	}

	assert.Equal(t, span(2, 100), seqs)
}

func TestClosesAClientThatFloodsTheService(t *testing.T) {
	f := serve(t, setup{opts: func(o *stream.Options) { o.PageSize = 10 }})
	f.journal("usr_a", 100)
	f.source.SlowAfter(50 * time.Millisecond)
	c, _ := f.connect("usr_a")

	c.subscribe(1)
	for nonce := range int64(100) {
		if err := c.ws.Write(t.Context(), websocket.MessageBinary, mustMarshal(t, ping(nonce))); err != nil {
			break
		}
	}

	requireClose(t, c.closed(), websocket.StatusPolicyViolation, "TOO_MANY_FRAMES")
}

func ping(nonce int64) *hubloov1.ClientFrame {
	return &hubloov1.ClientFrame{Frame: &hubloov1.ClientFrame_Ping{Ping: &hubloov1.Ping{Nonce: nonce}}}
}

func mustMarshal(t *testing.T, msg proto.Message) []byte {
	t.Helper()
	data, err := proto.Marshal(msg)
	require.NoError(t, err)
	return data
}

func TestIgnoresAnUnknownFrame(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")

	c.write(&hubloov1.ClientFrame{})

	c.quiet()
}

func TestKeepsAClientThatAnswersThePings(t *testing.T) {
	f := serve(t, setup{opts: func(o *stream.Options) {
		o.PingInterval = 10 * time.Millisecond
		o.PingTimeout = time.Second
	}})
	c, _ := f.connect("usr_a")
	frames := make(chan *hubloov1.ServerFrame, 1)

	// A pending read lets the client answer the pings of the service meanwhile.
	go func() {
		if frame, err := c.read(); err == nil {
			frames <- frame
		}
		close(frames)
	}()
	time.Sleep(150 * time.Millisecond)
	c.ping(5)

	frame, open := <-frames
	require.True(t, open, "the service closed a client that answered its pings")
	assert.Equal(t, int64(5), frame.GetPong().GetNonce())
}

func TestClosesAClientThatStopsAnsweringThePings(t *testing.T) {
	f := serve(t, setup{opts: func(o *stream.Options) {
		o.PingInterval = 10 * time.Millisecond
		o.PingTimeout = 20 * time.Millisecond
	}})
	c := f.dial("usr_a")

	// Not reading, the client never answers the pings.
	time.Sleep(200 * time.Millisecond)

	err := c.closed()
	assert.Equal(t, websocket.StatusCode(-1), websocket.CloseStatus(err), "a dead client gets no close frame")
}

func TestDropsAClientThatFallsBehindWithoutBlockingThePublisher(t *testing.T) {
	f := serve(t, setup{bus: memory.New(8), opts: func(o *stream.Options) { o.WriteTimeout = time.Second }})
	c, _ := f.connect("usr_a")
	c.subscribe(0)
	c.quiet()
	delta := &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Live{Live: &hubloov1.LiveEvent{
		SessionId: "ses_01",
		Change:    &hubloov1.LiveEvent_TextDelta{TextDelta: &hubloov1.TextDelta{ItemId: "itm_01", Text: strings.Repeat("x", 1024)}},
	}}}

	published := make(chan struct{})
	go func() {
		defer close(published)
		for range 20_000 {
			f.bus.Publish("usr_a", delta)
		}
	}()
	select {
	case <-published:
	case <-time.After(5 * time.Second):
		require.Fail(t, "the publisher waited for the client")
	}

	err := c.closed()
	if status := websocket.CloseStatus(err); status != -1 {
		requireClose(t, err, websocket.StatusTryAgainLater, bus.ErrOverflow.Error())
	}
}

// overflowed is a bus whose subscriptions have already fallen behind.
type overflowed struct{}

func (overflowed) Publish(string, *hubloov1.ServerFrame) {}

func (overflowed) Subscribe(string) bus.Subscription { return &dropped{frames: closedFrames()} }

type dropped struct{ frames chan *hubloov1.ServerFrame }

func (d *dropped) Frames() <-chan *hubloov1.ServerFrame { return d.frames }
func (*dropped) Err() error                             { return bus.ErrOverflow }
func (*dropped) Close()                                 {}

func closedFrames() chan *hubloov1.ServerFrame {
	frames := make(chan *hubloov1.ServerFrame)
	close(frames)
	return frames
}

func TestTellsADroppedClientWhyItWasDropped(t *testing.T) {
	f := serve(t, setup{bus: overflowed{}})
	c, _ := f.connect("usr_a")

	c.subscribe(0)

	requireClose(t, c.closed(), websocket.StatusTryAgainLater, bus.ErrOverflow.Error())
}

func TestNeverSendsTheFramesOfAnotherUser(t *testing.T) {
	f := serve(t, setup{})
	f.journal("usr_a", 3)
	f.journal("usr_b", 1)
	a, helloA := f.connect("usr_a")
	b, helloB := f.connect("usr_b")
	a.subscribe(helloA.GetCursor())
	b.subscribe(helloB.GetCursor())
	a.quiet()
	b.quiet()

	f.journal("usr_a", 5)
	f.bus.Publish("usr_a", liveFrame("ses_a"))
	f.journal("usr_b", 1)

	assert.Equal(t, int64(3), helloA.GetCursor())
	assert.Equal(t, int64(1), helloB.GetCursor())
	assert.Equal(t, []int64{2}, b.events(1))
	b.quiet()
	assert.Equal(t, span(4, 8), a.events(5))
}

func TestResumesFromTheLastSequenceAfterAReconnect(t *testing.T) {
	f := serve(t, setup{})
	first, _ := f.connect("usr_a")
	first.subscribe(0)
	first.quiet()
	f.journal("usr_a", 5)
	got := first.events(5)
	require.NoError(t, first.ws.Close(websocket.StatusNormalClosure, ""))

	f.journal("usr_a", 3)
	second, hello := f.connect("usr_a")
	second.subscribe(got[len(got)-1])

	assert.Equal(t, int64(8), hello.GetCursor())
	assert.Equal(t, []int64{6, 7, 8}, second.events(3))
	f.journal("usr_a", 1)
	assert.Equal(t, []int64{9}, second.events(1))
}

func TestRefusesARequestWithoutAUser(t *testing.T) {
	f := serve(t, setup{})
	req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, f.server.URL, nil)
	require.NoError(t, err)

	resp, err := http.DefaultClient.Do(req)
	require.NoError(t, err)
	defer resp.Body.Close()

	assert.Equal(t, http.StatusUnauthorized, resp.StatusCode)
	var envelope hubloov1.Error
	body, err := io.ReadAll(resp.Body)
	require.NoError(t, err)
	require.NoError(t, protojson.Unmarshal(body, &envelope))
	assert.Equal(t, "UNAUTHENTICATED", envelope.GetCode())
}

func TestAnswersInternalWhenTheUserCannotBeFound(t *testing.T) {
	f := serve(t, setup{})
	req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, f.server.URL, nil)
	require.NoError(t, err)
	req.Header.Set("X-User", "broken")

	resp, err := http.DefaultClient.Do(req)
	require.NoError(t, err)
	defer resp.Body.Close()

	assert.Equal(t, http.StatusInternalServerError, resp.StatusCode)
	var envelope hubloov1.Error
	body, err := io.ReadAll(resp.Body)
	require.NoError(t, err)
	require.NoError(t, protojson.Unmarshal(body, &envelope))
	assert.Equal(t, "INTERNAL", envelope.GetCode())
}

func TestRefusesARequestWhoseBodyIsTooLargeToCheck(t *testing.T) {
	f := serve(t, setup{})
	req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, f.server.URL, nil)
	require.NoError(t, err)
	req.Header.Set("X-User", "large")

	resp, err := http.DefaultClient.Do(req)
	require.NoError(t, err)
	defer resp.Body.Close()

	assert.Equal(t, http.StatusRequestEntityTooLarge, resp.StatusCode)
	var envelope hubloov1.Error
	body, err := io.ReadAll(resp.Body)
	require.NoError(t, err)
	require.NoError(t, protojson.Unmarshal(body, &envelope))
	assert.Equal(t, "PAYLOAD_TOO_LARGE", envelope.GetCode())
}

func TestRefusesARequestThatIsNoWebSocket(t *testing.T) {
	f := serve(t, setup{})
	req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, f.server.URL, nil)
	require.NoError(t, err)
	req.Header.Set("X-User", "usr_a")

	resp, err := http.DefaultClient.Do(req)
	require.NoError(t, err)
	defer resp.Body.Close()

	assert.Equal(t, http.StatusUpgradeRequired, resp.StatusCode)
}

func TestClosesOnAFrameThatIsNotBinary(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")

	require.NoError(t, c.ws.Write(t.Context(), websocket.MessageText, []byte("{}")))

	requireClose(t, c.closed(), websocket.StatusUnsupportedData, "BINARY_FRAMES_ONLY")
}

func TestClosesOnAFrameThatIsNoProtobuf(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")

	require.NoError(t, c.ws.Write(t.Context(), websocket.MessageBinary, []byte{0xff, 0xff}))

	requireClose(t, c.closed(), websocket.StatusUnsupportedData, "BAD_FRAME")
}

func TestClosesWhenTheMachineCannotBeRead(t *testing.T) {
	machines := mocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(nil, errors.New("disk"))
	f := serve(t, setup{machines: machines})

	c := f.dial("usr_a")

	requireClose(t, c.closed(), websocket.StatusInternalError, "INTERNAL")
}

func TestClosesWhenTheCursorCannotBeRead(t *testing.T) {
	f := serve(t, setup{})
	f.source.FailCursor(errors.New("disk"))

	c := f.dial("usr_a")

	requireClose(t, c.closed(), websocket.StatusInternalError, "INTERNAL")
}

func TestClosesWhenTheCursorCannotBeReadToSubscribe(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")
	f.source.FailCursor(errors.New("disk"))

	c.subscribe(0)

	requireClose(t, c.closed(), websocket.StatusInternalError, "INTERNAL")
}

func TestClosesWhenTheJournalCannotBeRead(t *testing.T) {
	f := serve(t, setup{})
	f.journal("usr_a", 3)
	c, _ := f.connect("usr_a")
	f.source.FailAfter(errors.New("disk"))

	c.subscribe(1)

	requireClose(t, c.closed(), websocket.StatusInternalError, "INTERNAL")
}

func TestShutdownClosesTheStreamsAndRefusesNewOnes(t *testing.T) {
	f := serve(t, setup{})
	c, _ := f.connect("usr_a")
	c.subscribe(0)
	c.quiet()
	closed := make(chan error, 1)
	go func() { closed <- c.closed() }()

	require.NoError(t, f.stream.Shutdown(t.Context()))

	requireClose(t, <-closed, websocket.StatusGoingAway, "SHUTTING_DOWN")
	_, resp, err := websocket.Dial(t.Context(), "ws"+strings.TrimPrefix(f.server.URL, "http"), &websocket.DialOptions{
		HTTPHeader: http.Header{"X-User": []string{"usr_a"}},
	})
	require.Error(t, err)
	assert.Equal(t, http.StatusServiceUnavailable, resp.StatusCode)
}

func TestShutdownDuringAReplayClosesAsShuttingDown(t *testing.T) {
	f := serve(t, setup{opts: func(o *stream.Options) { o.PageSize = 10 }})
	f.journal("usr_a", 100)
	f.source.SlowAfter(50 * time.Millisecond)
	c, _ := f.connect("usr_a")
	c.subscribe(1)
	require.Len(t, c.events(10), 10)
	closed := make(chan error, 1)
	go func() { closed <- c.closed() }()

	require.NoError(t, f.stream.Shutdown(t.Context()))

	requireClose(t, <-closed, websocket.StatusGoingAway, "SHUTTING_DOWN")
}

func TestShutdownGivesUpWhenItsContextEnds(t *testing.T) {
	f := serve(t, setup{})
	// Not reading, the client leaves the close handshake of the service waiting.
	f.connect("usr_a")
	expired, cancel := context.WithCancel(t.Context())
	cancel()

	err := f.stream.Shutdown(expired)

	require.ErrorIs(t, err, context.Canceled)
}

func TestEmptySourceHasNoEvent(t *testing.T) {
	source := stream.NewEmptySource()

	cursor, err := source.Cursor(t.Context(), "usr_a")
	require.NoError(t, err)
	events, err := source.After(t.Context(), "usr_a", 0, 10)
	require.NoError(t, err)

	assert.Zero(t, cursor)
	assert.Empty(t, events)
}

func TestModuleProvidesTheStreamAndClosesItOnStop(t *testing.T) {
	machines := mocks.NewMachineService(t)
	var got stream.Stream
	app := fxtest.New(t,
		stream.Module,
		fx.Supply(fx.Annotate(headerIdentity{}, fx.As(new(identity.Identity)))),
		fx.Supply(fx.Annotate(memory.New(8), fx.As(new(bus.Bus)))),
		fx.Provide(stream.NewEmptySource),
		fx.Supply(fx.Annotate(streamtest.NewSource(), fx.As(new(stream.StateSource)))),
		fx.Supply(fx.Annotate(machines, fx.As(new(machine.MachineService)))),
		fx.Supply(zerolog.Nop()),
		fx.Populate(&got),
	)

	app.RequireStart().RequireStop()

	rec := httptest.NewRecorder()
	req := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/stream", http.NoBody)
	req.Header.Set("X-User", "usr_a")
	got.ServeHTTP(rec, req)
	assert.Equal(t, http.StatusServiceUnavailable, rec.Code)
}

func TestDisconnectClosesTheStreamsOfTheUserOnly(t *testing.T) {
	f := serve(t, setup{})
	first, _ := f.connect("usr_a")
	second, _ := f.connect("usr_a")
	other, _ := f.connect("usr_b")

	f.stream.Disconnect("usr_a")

	requireClose(t, first.closed(), websocket.StatusPolicyViolation, "DISCONNECTED")
	requireClose(t, second.closed(), websocket.StatusPolicyViolation, "DISCONNECTED")
	other.ping(1)
	assert.NotNil(t, other.next().GetPong(), "the stream of another user stays open")
	f.stream.Disconnect("usr_nobody")
}

// disconnectingIdentity disconnects the user while it resolves them, as a revocation landing between
// the resolution of a stream and its start would.
type disconnectingIdentity struct{ stream *stream.Stream }

func (d disconnectingIdentity) UserID(r *http.Request) (string, error) {
	userID := r.Header.Get("X-User")
	(*d.stream).Disconnect(userID)
	return userID, nil
}

func TestDisconnectCutsAStreamWhoseUserItRacedWith(t *testing.T) {
	var s stream.Stream
	machines := mocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(studio, nil).Maybe()
	source := streamtest.NewSource()
	s = stream.NewStreamWithOptions(disconnectingIdentity{stream: &s}, memory.New(16), source, source, machines, zerolog.Nop(), stream.DefaultOptions())
	server := httptest.NewServer(s)
	t.Cleanup(func() {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		assert.NoError(t, s.Shutdown(ctx))
		server.Close()
	})
	f := &fixture{t: t, stream: s, server: server, source: source}

	c := f.dial("usr_a")

	requireClose(t, c.closed(), websocket.StatusPolicyViolation, "DISCONNECTED")
}

// handOver resolves the user as a handler of a listener does before the stream: it takes the
// generation first, then a Disconnect lands, then it resolves the user.
type handOver struct{ stream stream.Stream }

func (h handOver) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	gen := h.stream.Generation()
	h.stream.Disconnect(r.Header.Get("X-User"))
	ctx := identity.WithUser(stream.WithGeneration(r.Context(), gen), r.Header.Get("X-User"))
	h.stream.ServeHTTP(w, r.WithContext(ctx))
}

func TestAStreamCountsFromTheGenerationItsListenerTook(t *testing.T) {
	machines := mocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(studio, nil).Maybe()
	source := streamtest.NewSource()
	s := stream.NewStreamWithOptions(identity.Resolved(), memory.New(16), source, source, machines, zerolog.Nop(), stream.DefaultOptions())
	server := httptest.NewServer(handOver{stream: s})
	t.Cleanup(func() {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		assert.NoError(t, s.Shutdown(ctx))
		server.Close()
	})
	f := &fixture{t: t, stream: s, server: server, source: source}
	before := s.Generation()

	c := f.dial("usr_a")

	requireClose(t, c.closed(), websocket.StatusPolicyViolation, "DISCONNECTED")
	assert.Equal(t, before+1, s.Generation())
}

func TestAGenerationTravelsInTheContext(t *testing.T) {
	_, ok := stream.GenerationFrom(t.Context())
	assert.False(t, ok)
	got, ok := stream.GenerationFrom(stream.WithGeneration(t.Context(), 7))
	assert.True(t, ok)
	assert.Equal(t, uint64(7), got)
}
