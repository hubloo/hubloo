package session_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
)

func TestRedactEmptiesTheSecretsOfTheSettings(t *testing.T) {
	s := sessiontest.Full()
	s.Settings.Env = map[string]string{"ANTHROPIC_API_KEY": "sk-secret", "ANTHROPIC_BASE_URL": "https://example.com"}
	s.Settings.Credentials = map[string]string{"github": "ghu_secret"}
	s.Settings.ClaudeSettingsJson = `{"env":{"TOKEN":"secret"}}`
	original := proto.CloneOf(s)

	got := session.Redact(s)

	assert.Equal(t, map[string]string{"ANTHROPIC_API_KEY": "", "ANTHROPIC_BASE_URL": ""}, got.GetSettings().GetEnv())
	assert.Equal(t, map[string]string{"github": ""}, got.GetSettings().GetCredentials())
	assert.Empty(t, got.GetSettings().GetClaudeSettingsJson())
	assert.True(t, proto.Equal(original, s), "the session itself is untouched")
	got.Settings.Env = original.GetSettings().GetEnv()
	got.Settings.Credentials = original.GetSettings().GetCredentials()
	got.Settings.ClaudeSettingsJson = original.GetSettings().GetClaudeSettingsJson()
	assert.True(t, proto.Equal(original, got), "everything else is kept")
}

func TestRedactKeepsASessionWithoutSettings(t *testing.T) {
	s := &hubloov1.Session{Id: "ses_1"}

	got := session.Redact(s)

	assert.True(t, proto.Equal(s, got))
	assert.NotSame(t, s, got)
}

func TestRedactKeepsNil(t *testing.T) {
	assert.Nil(t, session.Redact(nil))
}
