package tail_test

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/tail"
)

// source gives its frames, then ends with err.
type source struct {
	frames []*hubloov1.ServerFrame
	err    error
	after  int64
}

func (s *source) Address() string { return "unix:/tmp/hubloo.sock" }

func (s *source) Watch(_ context.Context, after int64, fn func(*hubloov1.ServerFrame) error) error {
	s.after = after
	for _, f := range s.frames {
		if err := fn(f); err != nil {
			return err
		}
	}
	return s.err
}

func sessionFrame() *hubloov1.ServerFrame {
	return &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: &hubloov1.Event{Seq: 3, Change: &hubloov1.Event_Session{
		Session: &hubloov1.Session{Id: "ses_1", Settings: &hubloov1.SessionSettings{
			Model: "opus", Env: map[string]string{"ANTHROPIC_API_KEY": "sk-secret"},
			Credentials: map[string]string{"github": "ghu-token"}, ClaudeSettingsJson: `{"apiKeyHelper":"x"}`,
		}},
	}}}}
}

func TestPrintWritesEachFrameWithTheSecretsRedacted(t *testing.T) {
	frame := sessionFrame()
	text := &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Live{Live: &hubloov1.LiveEvent{
		SessionId: "ses_1", Change: &hubloov1.LiveEvent_TextDelta{TextDelta: &hubloov1.TextDelta{Text: "Hello"}},
	}}}
	src := &source{frames: []*hubloov1.ServerFrame{frame, text}, err: context.Canceled}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	var out bytes.Buffer

	require.NoError(t, tail.Print(ctx, src, 7, &out))

	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	require.Len(t, lines, 2)
	assert.Contains(t, lines[0], `"ANTHROPIC_API_KEY":""`)
	assert.Contains(t, lines[0], `"opus"`)
	assert.NotContains(t, out.String(), "sk-secret")
	assert.NotContains(t, out.String(), "ghu-token")
	assert.NotContains(t, out.String(), "apiKeyHelper")
	assert.Contains(t, lines[1], "Hello", "the text of the agent is printed in clear")
	assert.Equal(t, "sk-secret", frame.GetEvent().GetSession().GetSettings().GetEnv()["ANTHROPIC_API_KEY"],
		"the frame is left as is")
	assert.Equal(t, int64(7), src.after)
}

func TestPrintReturnsWhyTheStreamEnded(t *testing.T) {
	err := tail.Print(t.Context(), &source{err: errors.New("gone")}, tail.FromNow, &bytes.Buffer{})

	require.ErrorContains(t, err, "gone")
}

func TestPrintFailsWhenItCannotWrite(t *testing.T) {
	err := tail.Print(t.Context(), &source{frames: []*hubloov1.ServerFrame{sessionFrame()}}, 0, failingWriter{})

	require.ErrorContains(t, err, "write a frame")
}

type failingWriter struct{}

func (failingWriter) Write([]byte) (int, error) { return 0, errors.New("closed") }

func TestCommandReadsTheStreamOfTheSocketOfTheService(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", "/tmp/hubloo-test-data")
	var socket string
	src := &source{err: errors.New("no service")}
	cmd := tail.Command(func(path string) tail.Source { socket = path; return src })
	cmd.SetArgs([]string{"--after", "4"})
	cmd.SetOut(&bytes.Buffer{})
	cmd.SetErr(&bytes.Buffer{})

	err := cmd.ExecuteContext(t.Context())

	require.ErrorContains(t, err, "no service")
	assert.Equal(t, "/tmp/hubloo-test-data/hubloo.sock", socket)
	assert.Equal(t, int64(4), src.after)
}
