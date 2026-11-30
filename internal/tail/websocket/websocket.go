// Package websocket follows the stream of the service over its WebSocket, on the Unix socket of
// the service.
package websocket

import (
	"context"
	"fmt"
	"net"
	"net/http"

	"github.com/coder/websocket"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/tail"
)

// maxFrame bounds a frame of the service: an item holds at most a diff and an output cut short.
const maxFrame = 16 << 20

type source struct {
	socket string
	client *http.Client
}

// New returns the Source that reads the stream of the service listening on the Unix socket at
// path.
func New(path string) tail.Source {
	dialer := &net.Dialer{}
	return &source{socket: path, client: &http.Client{Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return dialer.DialContext(ctx, "unix", path)
		},
	}}}
}

func (s *source) Address() string {
	return "unix:" + s.socket
}

func (s *source) Watch(ctx context.Context, after int64, fn func(*hubloov1.ServerFrame) error) error {
	// The host is ignored: the transport always dials the socket.
	ws, resp, err := websocket.Dial(ctx, "ws://hubloo/v1/stream", &websocket.DialOptions{HTTPClient: s.client})
	if resp != nil && resp.Body != nil {
		_ = resp.Body.Close()
	}
	if err != nil {
		return fmt.Errorf("open the stream on %s: %w", s.Address(), err)
	}
	defer func() { _ = ws.CloseNow() }()
	ws.SetReadLimit(maxFrame)
	subscribed := false
	for {
		frame, err := read(ctx, ws)
		if err != nil {
			return err
		}
		if err := fn(frame); err != nil {
			return err
		}
		if subscribed || frame.GetHello() == nil {
			continue
		}
		from := after
		if from == tail.FromNow {
			from = frame.GetHello().GetCursor()
		}
		if err := write(ctx, ws, &hubloov1.ClientFrame{Frame: &hubloov1.ClientFrame_Subscribe{
			Subscribe: &hubloov1.Subscribe{After: from},
		}}); err != nil {
			return err
		}
		subscribed = true
	}
}

func read(ctx context.Context, ws *websocket.Conn) (*hubloov1.ServerFrame, error) {
	_, data, err := ws.Read(ctx)
	if err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err() //nolint:wrapcheck // the end the caller asked for
		}
		return nil, fmt.Errorf("read the stream: %w", err)
	}
	frame := &hubloov1.ServerFrame{}
	if err := proto.Unmarshal(data, frame); err != nil {
		return nil, fmt.Errorf("decode a frame: %w", err)
	}
	return frame, nil
}

func write(ctx context.Context, ws *websocket.Conn, frame *hubloov1.ClientFrame) error {
	data, err := proto.Marshal(frame)
	if err != nil {
		return fmt.Errorf("encode a frame: %w", err)
	}
	if err := ws.Write(ctx, websocket.MessageBinary, data); err != nil {
		return fmt.Errorf("write to the stream: %w", err)
	}
	return nil
}
