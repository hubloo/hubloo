package e2e_test

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"io/fs"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/rs/zerolog"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/api"
	"github.com/hubloo/hubloo/internal/app"
	"github.com/hubloo/hubloo/internal/config"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/remember"
)

// timeout bounds every wait of the test: the whole scenario takes far less.
const timeout = 10 * time.Second

// fakeRunner is the path of the fake runner, a link named hubloo-runner to the test binary, and
// fakeBin the folder holding it, the fake claude, the fake login shell zsh and the fake remember.
var fakeRunner, fakeBin string

func TestMain(m *testing.M) {
	switch filepath.Base(os.Args[0]) {
	case "hubloo-runner":
		fakeRunnerMain()
		fakeExit(0)
	case "claude":
		// The service only asks the version of claude.
		_, _ = os.Stdout.WriteString("2.1.300 (Claude Code)\n")
		fakeExit(0)
	case "zsh":
		fakeShellMain()
		fakeExit(0)
	case "remember":
		fakeRememberMain()
		fakeExit(0)
	}
	os.Exit(linkAndRun(m))
}

func linkAndRun(m *testing.M) int {
	self, err := os.Executable()
	if err != nil {
		_, _ = fmt.Fprintln(os.Stderr, "find the test binary:", err)
		return 1
	}
	dir, err := os.MkdirTemp("", "e2e-bin")
	if err != nil {
		_, _ = fmt.Fprintln(os.Stderr, err)
		return 1
	}
	defer func() { _ = os.RemoveAll(dir) }()
	fakeBin = dir
	fakeRunner = filepath.Join(dir, "hubloo-runner")
	if err := os.Symlink(self, fakeRunner); err != nil {
		_, _ = fmt.Fprintln(os.Stderr, "link the fake runner:", err)
		return 1
	}
	// A hard link: the service resolves the symbolic links of claude, which would name it after the
	// test binary. A new executable would also take seconds to run first on macOS, which assesses it.
	for _, name := range []string{"claude", "zsh", "remember"} {
		if err := os.Link(self, filepath.Join(dir, name)); err != nil {
			_, _ = fmt.Fprintln(os.Stderr, "link the fake", name+":", err)
			return 1
		}
	}
	// macOS assesses a new executable the first time it runs, which takes seconds on a loaded
	// machine: run each fake once here, outside the time the test gives them.
	for _, fake := range []string{fakeRunner, filepath.Join(dir, "claude"), filepath.Join(dir, "zsh"), filepath.Join(dir, "remember")} {
		if err := exec.CommandContext(context.Background(), fake, "--version").Run(); err != nil {
			_, _ = fmt.Fprintln(os.Stderr, "run the fake", filepath.Base(fake)+":", err)
			return 1
		}
	}
	return m.Run()
}

// syncBuffer collects what the goroutines of the service and of the test write.
type syncBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *syncBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *syncBuffer) Bytes() []byte {
	b.mu.Lock()
	defer b.mu.Unlock()
	return bytes.Clone(b.buf.Bytes())
}

// harness runs the real service on a data directory and talks to it through its Unix socket.
type harness struct {
	t   *testing.T
	cfg config.Config
	app *fx.App
	// logs are the logs of the service, every run of it.
	logs *syncBuffer
	// seen is every body of the API and every frame of the stream the service answered.
	seen *syncBuffer
}

func newHarness(t *testing.T) *harness {
	t.Helper()
	// A Unix socket needs a short path, which the temporary directory of macOS is not.
	dir, err := os.MkdirTemp("/tmp", "e2e")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	// The service finds claude in PATH: the fake one comes first.
	t.Setenv("PATH", fakeBin+string(os.PathListSeparator)+os.Getenv("PATH"))
	h := &harness{
		t: t,
		// The conversations of Claude Code are those of the test, never those of the machine.
		cfg:  config.Config{DataDir: dir, RunnerPath: fakeRunner, ClaudeProjectsDir: t.TempDir()},
		logs: &syncBuffer{},
		seen: &syncBuffer{},
	}
	t.Cleanup(func() {
		if t.Failed() {
			t.Logf("logs of the service:\n%s", h.logs.Bytes())
		}
	})
	return h
}

// start starts the service, as hubloo serve does.
func (h *harness) start() {
	h.t.Helper()
	log := zerolog.New(h.logs).Level(zerolog.DebugLevel).With().Timestamp().Logger()
	h.app = fx.New(
		app.Modules(h.cfg, log),
		// A start waits for what the fake remember tells, however slow the machine running the tests:
		// a session plugs Remember from its first start.
		fx.Decorate(func(opts remember.PluggerOptions) remember.PluggerOptions {
			opts.Wait = timeout
			return opts
		}),
	)
	ctx, cancel := context.WithTimeout(h.t.Context(), timeout)
	defer cancel()
	require.NoError(h.t, h.app.Start(ctx))
	stopped := h.app
	h.t.Cleanup(func() {
		ctx, cancel := context.WithTimeout(context.Background(), timeout)
		defer cancel()
		_ = stopped.Stop(ctx)
	})
}

// crashed returns a harness, not started, over a copy of the data of the running service as it
// stands: what a service that crashed at this moment would leave behind, since the copy is taken
// without the stop that ends the work in progress.
func (h *harness) crashed() *harness {
	h.t.Helper()
	dir, err := os.MkdirTemp("/tmp", "e2e")
	require.NoError(h.t, err)
	h.t.Cleanup(func() { _ = os.RemoveAll(dir) })
	require.NoError(h.t, filepath.WalkDir(h.cfg.DataDir, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(h.cfg.DataDir, path)
		if err != nil {
			return err
		}
		target := filepath.Join(dir, rel)
		switch {
		case entry.IsDir():
			return os.MkdirAll(target, 0o700)
		case !entry.Type().IsRegular():
			return nil // the socket of the service
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		return os.WriteFile(target, data, 0o600)
	}))
	cfg := h.cfg
	cfg.DataDir = dir
	left := &harness{t: h.t, cfg: cfg, logs: &syncBuffer{}, seen: &syncBuffer{}}
	h.t.Cleanup(func() {
		if h.t.Failed() {
			h.t.Logf("logs of the service started on the copy:\n%s", left.logs.Bytes())
		}
	})
	return left
}

// stop stops the service and waits for its agents to stop.
func (h *harness) stop() {
	h.t.Helper()
	ctx, cancel := context.WithTimeout(h.t.Context(), timeout)
	defer cancel()
	require.NoError(h.t, h.app.Stop(ctx))
}

func (h *harness) client() *http.Client {
	return &http.Client{Timeout: timeout, Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", h.cfg.SocketPath())
		},
	}}
}

// call sends req to a route of the API in protobuf, as the app does, and reads its answer into
// resp; the route must answer 200.
func (h *harness) call(method, path string, req, resp proto.Message) {
	h.t.Helper()
	var body io.Reader
	if req != nil {
		data, err := proto.Marshal(req)
		require.NoError(h.t, err)
		body = bytes.NewReader(data)
	}
	r, err := http.NewRequestWithContext(h.t.Context(), method, "http://hubloo"+path, body)
	require.NoError(h.t, err)
	r.Header.Set("Accept", api.ContentTypeProtobuf)
	r.Header.Set("Content-Type", api.ContentTypeProtobuf)
	got, err := h.client().Do(r)
	require.NoError(h.t, err)
	defer got.Body.Close()
	data, err := io.ReadAll(got.Body)
	require.NoError(h.t, err)
	_, _ = h.seen.Write(data)
	require.Equal(h.t, http.StatusOK, got.StatusCode, "%s %s: %s", method, path, data)
	if resp != nil {
		require.NoError(h.t, proto.Unmarshal(data, resp))
	}
}

// getJSON reads a route of the API in JSON, the encoding of everyone but the app.
func (h *harness) getJSON(path string) []byte {
	h.t.Helper()
	r, err := http.NewRequestWithContext(h.t.Context(), http.MethodGet, "http://hubloo"+path, nil)
	require.NoError(h.t, err)
	got, err := h.client().Do(r)
	require.NoError(h.t, err)
	defer got.Body.Close()
	data, err := io.ReadAll(got.Body)
	require.NoError(h.t, err)
	_, _ = h.seen.Write(data)
	require.Equal(h.t, http.StatusOK, got.StatusCode, "GET %s: %s", path, data)
	return data
}

// stream is a client of the WebSocket of the events.
type stream struct {
	h      *harness
	ws     *websocket.Conn
	frames chan *hubloov1.ServerFrame
	pings  int64
}

// dial opens the stream and reads its Hello.
func (h *harness) dial() (*stream, *hubloov1.Hello) {
	h.t.Helper()
	ws, _, err := websocket.Dial(h.t.Context(), "ws://hubloo/v1/stream", &websocket.DialOptions{HTTPClient: h.client()})
	require.NoError(h.t, err)
	s := &stream{h: h, ws: ws, frames: make(chan *hubloov1.ServerFrame, 4096)}
	go s.read()
	h.t.Cleanup(func() { _ = ws.CloseNow() })
	hello := s.next().GetHello()
	require.NotNil(h.t, hello, "the stream opens with Hello")
	return s, hello
}

// read hands the frames of the service to frames until the stream ends.
func (s *stream) read() {
	defer close(s.frames)
	for {
		typ, data, err := s.ws.Read(context.Background())
		if err != nil {
			return
		}
		_, _ = s.h.seen.Write(data)
		frame := &hubloov1.ServerFrame{}
		if typ != websocket.MessageBinary || proto.Unmarshal(data, frame) != nil {
			frame = nil
		}
		s.frames <- frame
	}
}

// next returns the next frame.
func (s *stream) next() *hubloov1.ServerFrame {
	s.h.t.Helper()
	select {
	case frame, ok := <-s.frames:
		require.True(s.h.t, ok, "the stream ended")
		require.NotNil(s.h.t, frame, "the service wrote a frame that is not a ServerFrame")
		return frame
	case <-time.After(timeout):
		require.FailNow(s.h.t, "no frame in time")
		return nil
	}
}

func (s *stream) write(frame *hubloov1.ClientFrame) {
	s.h.t.Helper()
	data, err := proto.Marshal(frame)
	require.NoError(s.h.t, err)
	require.NoError(s.h.t, s.ws.Write(s.h.t.Context(), websocket.MessageBinary, data))
}

// sync pings the service and returns the frames it wrote before the pong: since the service
// answers the frames of the client in order, everything a previous frame of the client caused is
// among them.
func (s *stream) sync() []*hubloov1.ServerFrame {
	s.h.t.Helper()
	s.pings++
	nonce := s.pings
	s.write(&hubloov1.ClientFrame{Frame: &hubloov1.ClientFrame_Ping{Ping: &hubloov1.Ping{Nonce: nonce}}})
	var frames []*hubloov1.ServerFrame
	for {
		frame := s.next()
		if frame.GetPong().GetNonce() == nonce {
			return frames
		}
		frames = append(frames, frame)
	}
}

// fingerprint pings the service for the fingerprint of the state and returns the frames it wrote
// before the pong, and the fingerprint.
func (s *stream) fingerprint() ([]*hubloov1.ServerFrame, *hubloov1.StateFingerprint) {
	s.h.t.Helper()
	s.pings++
	nonce := s.pings
	s.write(&hubloov1.ClientFrame{Frame: &hubloov1.ClientFrame_Ping{Ping: &hubloov1.Ping{Nonce: nonce, Fingerprint: true}}})
	var frames []*hubloov1.ServerFrame
	for {
		frame := s.next()
		if pong := frame.GetPong(); pong.GetNonce() == nonce {
			require.NotNil(s.h.t, pong.GetFingerprint(), "the pong holds the fingerprint asked for")
			return frames, pong.GetFingerprint()
		}
		frames = append(frames, frame)
	}
}

// subscribe subscribes from after and returns the events it replays.
func (s *stream) subscribe(after int64) []*hubloov1.ServerFrame {
	s.h.t.Helper()
	s.write(&hubloov1.ClientFrame{Frame: &hubloov1.ClientFrame_Subscribe{Subscribe: &hubloov1.Subscribe{After: after}}})
	return s.sync()
}

// until returns the frames up to the first that done accepts, that one included.
func (s *stream) until(done func(*hubloov1.ServerFrame) bool) []*hubloov1.ServerFrame {
	s.h.t.Helper()
	var frames []*hubloov1.ServerFrame
	for {
		frame := s.next()
		frames = append(frames, frame)
		if done(frame) {
			return frames
		}
	}
}

// closed waits for the service to close the stream, as it does when it stops.
func (s *stream) closed() {
	s.h.t.Helper()
	deadline := time.After(timeout)
	for {
		select {
		case _, ok := <-s.frames:
			if !ok {
				return
			}
		case <-deadline:
			require.FailNow(s.h.t, "the stream stayed open")
		}
	}
}

// describe is a frame in a line, to compare the frames with what is expected: "" for those whose
// timing varies (the activity, the pongs).
func describe(frame *hubloov1.ServerFrame) string {
	if delta := frame.GetLive().GetTextDelta(); delta != nil {
		return fmt.Sprintf("delta @%d %q", delta.GetOffset(), delta.GetText())
	}
	event := frame.GetEvent()
	if event == nil {
		return ""
	}
	if sess := event.GetSession(); sess != nil {
		line := "session " + strings.TrimPrefix(sess.GetState().String(), "SESSION_STATE_")
		if sess.GetTitle() != "" {
			line += fmt.Sprintf(" title=%q", sess.GetTitle())
		}
		var pending strings.Builder
		for _, p := range sess.GetPendingPermissions() {
			pending.WriteString(" pending=" + p.GetRequestId())
		}
		line += pending.String()
		if sess.GetArchived() {
			line += " archived"
		}
		return line
	}
	it := event.GetItem()
	if it == nil {
		// The modules, the git states and the projects follow the session in the background.
		return ""
	}
	switch content := it.GetContent().(type) {
	case *hubloov1.Item_UserMessage:
		return fmt.Sprintf("item user_message %q", content.UserMessage.GetText())
	case *hubloov1.Item_AgentText:
		return fmt.Sprintf("item agent_text %q", content.AgentText.GetText())
	case *hubloov1.Item_ToolCall:
		return fmt.Sprintf("item tool_call %s %s", content.ToolCall.GetName(),
			strings.TrimPrefix(content.ToolCall.GetStatus().String(), "TOOL_CALL_STATUS_"))
	case *hubloov1.Item_TurnEnded:
		return "item turn_ended"
	case *hubloov1.Item_Notice:
		return fmt.Sprintf("item notice %s %q", strings.TrimPrefix(content.Notice.GetKind().String(), "NOTICE_KIND_"),
			content.Notice.GetText())
	default:
		return fmt.Sprintf("item %T", content)
	}
}

func describeAll(frames []*hubloov1.ServerFrame) []string {
	lines := make([]string, 0, len(frames))
	for _, frame := range frames {
		if line := describe(frame); line != "" {
			lines = append(lines, line)
		}
	}
	return lines
}

// requireInOrder checks that the frames hold lines starting with those of want, in that order,
// other lines between them allowed.
func requireInOrder(t *testing.T, frames []*hubloov1.ServerFrame, want ...string) {
	t.Helper()
	got := describeAll(frames)
	next := 0
	for _, line := range got {
		if next < len(want) && strings.HasPrefix(line, want[next]) {
			next++
		}
	}
	require.Equal(t, len(want), next, "missing %q in:\n%s", want[min(next, len(want)-1)], strings.Join(got, "\n"))
}

// conversation returns the events of the sessions and their items among evs: the others, the
// modules, the git states and the projects, are journaled in the background as they change.
func conversation(evs []*hubloov1.Event) []*hubloov1.Event {
	var out []*hubloov1.Event
	for _, event := range evs {
		if event.GetSession() != nil || event.GetItem() != nil {
			out = append(out, event)
		}
	}
	return out
}

// events returns the durable events among frames.
func events(frames []*hubloov1.ServerFrame) []*hubloov1.Event {
	var out []*hubloov1.Event
	for _, frame := range frames {
		if event := frame.GetEvent(); event != nil {
			out = append(out, event)
		}
	}
	return out
}

func isSession(match func(*hubloov1.Session) bool) func(*hubloov1.ServerFrame) bool {
	return func(frame *hubloov1.ServerFrame) bool {
		sess := frame.GetEvent().GetSession()
		return sess != nil && match(sess)
	}
}
