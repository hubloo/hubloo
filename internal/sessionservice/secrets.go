package sessionservice

import (
	"context"
	"errors"
	"fmt"

	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/serverkey"
)

// SecretsInfo is the info the app seals the secrets of the settings of a session with
// (docs/remote.md).
const SecretsInfo = "hubloo-session-secrets-v1" //nolint:gosec // a label of the seal, no credential

// openSecrets returns settings with their sealed secrets opened: the variables, the tokens of the
// connectors and the settings of Claude Code they hold as if they had come in clear, and no sealed
// secrets left to store. Settings without sealed secrets come back as they are. It refuses with
// ErrInvalidArgument settings that carry secrets both sealed and in clear, sealed secrets that do
// not open with the sealing key of the service, and secrets in clear from a request not marked
// local: only the socket takes them, for an older app, so that what passes through a proxy in
// front of the network listener never holds a secret.
func (s *service) openSecrets(ctx context.Context, settings *hubloov1.SessionSettings) (*hubloov1.SessionSettings, error) {
	sealed := settings.GetSealedSecrets()
	inClear := len(settings.GetEnv()) > 0 || len(settings.GetCredentials()) > 0 || settings.GetClaudeSettingsJson() != ""
	switch {
	case len(sealed) == 0 && inClear && !identity.IsLocal(ctx):
		return nil, fmt.Errorf("%w: secrets in clear are taken on the socket only: seal them for the service", ErrInvalidArgument)
	case len(sealed) == 0:
		return settings, nil
	case inClear:
		return nil, fmt.Errorf("%w: the settings carry secrets both sealed and in clear", ErrInvalidArgument)
	}
	plaintext, err := s.opener.Open(ctx, sealed, SecretsInfo)
	if errors.Is(err, serverkey.ErrUnsealable) {
		return nil, fmt.Errorf("%w: the sealed secrets do not open with the sealing key of the service", ErrInvalidArgument)
	}
	if err != nil {
		return nil, fmt.Errorf("open the sealed secrets: %w", err)
	}
	secrets := &hubloov1.SessionSecrets{}
	if err := proto.Unmarshal(plaintext, secrets); err != nil {
		return nil, fmt.Errorf("%w: the sealed secrets are not the secrets of a session", ErrInvalidArgument)
	}
	opened := proto.CloneOf(settings)
	opened.SealedSecrets = nil
	opened.Env = secrets.GetEnv()
	opened.Credentials = secrets.GetCredentials()
	opened.ClaudeSettingsJson = secrets.GetClaudeSettingsJson()
	return opened, nil
}
