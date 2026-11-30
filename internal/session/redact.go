package session

import (
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Redact returns a copy of s fit to leave the service: the values of the environment and the
// tokens of the connectors of its settings are emptied, their names kept, and the settings.json of
// Claude Code is emptied. The app writes those secrets and must never read them back. s itself is
// left untouched, and a nil s stays nil.
func Redact(s *hubloov1.Session) *hubloov1.Session {
	if s == nil {
		return nil
	}
	redacted := proto.CloneOf(s)
	settings := redacted.GetSettings()
	if settings == nil {
		return redacted
	}
	for name := range settings.GetEnv() {
		settings.Env[name] = ""
	}
	for connector := range settings.GetCredentials() {
		settings.Credentials[connector] = ""
	}
	settings.ClaudeSettingsJson = ""
	return redacted
}
