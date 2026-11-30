package websocket_test

import (
	"context"
	"errors"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/tail"
	tailws "github.com/hubloo/hubloo/internal/tail/websocket"
)

// serve runs, on a Unix socket, a stream that says hello with the cursor 5, answers the
// subscription of the client with the event after it, then plays rest; it returns the socket and
// the channel of the subscriptions it got.
func serve(t *testing.T, rest func(ctx context.Context, ws *websocket.Conn)) (string, <-chan int64) {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "tail-")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	socket := filepath.Join(dir, "s.sock")
	listener, err := (&net.ListenConfig{}).Listen(t.Context(), "unix", socket)
	require.NoError(t, err)
	subscriptions := make(chan int64, 1)
	server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ws, err := websocket.Accept(w, r, nil)
		if err != nil {
			return
		}
		defer func() { _ = ws.CloseNow() }()
		send(r.Context(), ws, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Hello{Hello: &hubloov1.Hello{Cursor: 5}}})
		_, data, err := ws.Read(r.Context())
		if err != nil {
			return
		}
		var frame hubloov1.ClientFrame
		if proto.Unmarshal(data, &frame) != nil {
			return
		}
		subscriptions <- frame.GetSubscribe().GetAfter()
		send(r.Context(), ws, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: &hubloov1.Event{Seq: 6}}})
		rest(r.Context(), ws)
	}), ReadHeaderTimeout: waitFor}
	go func() { _ = server.Serve(listener) }()
	t.Cleanup(func() { _ = server.Close() })
	return socket, subscriptions
}

const waitFor = 5 * time.Second

func send(ctx context.Context, ws *websocket.Conn, frame *hubloov1.ServerFrame) {
	data, _ := proto.Marshal(frame)
	_ = ws.Write(ctx, websocket.MessageBinary, data)
}

var errEnough = errors.New("enough")

func TestWatchSubscribesFromNowAndGivesTheFrames(t *testing.T) {
	socket, subscriptions := serve(t, func(ctx context.Context, ws *websocket.Conn) { <-ctx.Done() })
	var seen []*hubloov1.ServerFrame

	err := tailws.New(socket).Watch(t.Context(), tail.FromNow, func(f *hubloov1.ServerFrame) error {
		seen = append(seen, f)
		if f.GetEvent() != nil {
			return errEnough
		}
		return nil
	})

	require.ErrorIs(t, err, errEnough)
	assert.Equal(t, int64(5), <-subscriptions)
	require.Len(t, seen, 2)
	assert.Equal(t, int64(5), seen[0].GetHello().GetCursor())
	assert.Equal(t, int64(6), seen[1].GetEvent().GetSeq())
	assert.Equal(t, "unix:"+socket, tailws.New(socket).Address())
}

func TestWatchReplaysAfterTheSequenceAsked(t *testing.T) {
	socket, subscriptions := serve(t, func(ctx context.Context, ws *websocket.Conn) {
		_ = ws.Close(websocket.StatusNormalClosure, "bye")
	})

	err := tailws.New(socket).Watch(t.Context(), 0, func(*hubloov1.ServerFrame) error { return nil })

	require.ErrorContains(t, err, "read the stream")
	assert.Equal(t, int64(0), <-subscriptions)
}

func TestWatchFailsOnAFrameItCannotRead(t *testing.T) {
	socket, _ := serve(t, func(ctx context.Context, ws *websocket.Conn) {
		_ = ws.Write(ctx, websocket.MessageBinary, []byte{0xff})
		<-ctx.Done()
	})

	err := tailws.New(socket).Watch(t.Context(), 0, func(*hubloov1.ServerFrame) error { return nil })

	require.ErrorContains(t, err, "decode a frame")
}

func TestWatchEndsWithItsContext(t *testing.T) {
	socket, _ := serve(t, func(ctx context.Context, ws *websocket.Conn) { <-ctx.Done() })
	ctx, cancel := context.WithCancel(t.Context())

	err := tailws.New(socket).Watch(ctx, 0, func(f *hubloov1.ServerFrame) error {
		if f.GetEvent() != nil {
			cancel()
		}
		return nil
	})

	require.ErrorIs(t, err, context.Canceled)
}

func TestWatchFailsWithoutAService(t *testing.T) {
	err := tailws.New("/tmp/no-hubloo-here.sock").Watch(t.Context(), 0, func(*hubloov1.ServerFrame) error { return nil })

	require.ErrorContains(t, err, "open the stream on unix:/tmp/no-hubloo-here.sock")
}
