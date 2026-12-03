package e2e_test

import (
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"net/http"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/serverkey"
	"github.com/hubloo/hubloo/internal/serverkey/serverkeytest"
	"github.com/hubloo/hubloo/internal/sessionservice"
	hubloostream "github.com/hubloo/hubloo/internal/stream"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// dialWithChallenge opens the stream with a challenge, as the app proving the service does, and
// reads its Hello.
func (h *harness) dialWithChallenge(challenge []byte) *hubloov1.Hello {
	h.t.Helper()
	ws, _, err := websocket.Dial(h.t.Context(), "ws://hubloo/v1/stream", &websocket.DialOptions{
		HTTPClient: h.client(),
		HTTPHeader: http.Header{hubloostream.ChallengeHeader: []string{base64.RawURLEncoding.EncodeToString(challenge)}},
	})
	require.NoError(h.t, err)
	s := &stream{h: h, ws: ws, frames: make(chan *hubloov1.ServerFrame, 4096)}
	go s.read()
	h.t.Cleanup(func() { _ = ws.CloseNow() })
	hello := s.next().GetHello()
	require.NotNil(h.t, hello, "the stream opens with Hello")
	return hello
}

// The app pins the keys of the machine, checks the proof of the Hello with them, seals the secrets
// of a session for the service, and the agent runs with them; the keys survive a restart.
func TestTheServiceProvesItselfAndOpensTheSecretsSealedForIt(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()

	// 1. The keys of the machine, the sealing one signed by the signing one.
	var machine hubloov1.GetMachineResponse
	h.call(http.MethodGet, "/v1/machine", nil, &machine)
	keys := machine.GetMachine().GetKeys()
	signing, err := p256.ParsePublicKey(keys.GetSigningPublicKey())
	require.NoError(t, err)
	sealingDigest := serverkey.SealingKeyDigest(keys.GetSealingPublicKey())
	assert.True(t, p256.Verify(signing, sealingDigest, keys.GetSealingKeySignature()))

	// 2. The proof of the Hello, for a challenge of the app.
	challenge := make([]byte, hubloostream.ChallengeSize)
	_, _ = rand.Read(challenge)
	hello := h.dialWithChallenge(challenge)
	assert.True(t, proto.Equal(keys, hello.GetMachine().GetKeys()))
	proofDigest := sha256.Sum256(append(append([]byte("hubloo-hello-v1"), challenge...), machine.GetMachine().GetId()...))
	assert.True(t, p256.Verify(signing, proofDigest[:], hello.GetServerProof()))

	// 3. A session whose secrets are sealed for the service.
	plaintext, err := proto.Marshal(&hubloov1.SessionSecrets{
		Env:                map[string]string{"ANTHROPIC_API_KEY": envSecret},
		Credentials:        map[string]string{"github": credentialSecret},
		ClaudeSettingsJson: `{"env":{"E2E_SETTING":"` + settingsSecret + `"}}`,
	})
	require.NoError(t, err)
	sealed, err := serverkeytest.Seal(keys.GetSealingPublicKey(), sessionservice.SecretsInfo, plaintext)
	require.NoError(t, err)
	var created hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: "List the files", ClientMessageId: "22222222-2222-4222-8222-222222222222",
		Settings: &hubloov1.SessionSettings{PermissionMode: "default", SealedSecrets: sealed},
	}, &created)
	assert.Equal(t, map[string]string{"ANTHROPIC_API_KEY": ""}, created.GetSession().GetSettings().GetEnv())
	assert.Equal(t, map[string]string{"github": ""}, created.GetSession().GetSettings().GetCredentials())
	assert.Empty(t, created.GetSession().GetSettings().GetSealedSecrets())
	require.Eventually(t, func() bool { return len(starts(t, cwd)) == 1 }, timeout, 10*time.Millisecond)
	ran := starts(t, cwd)[0]
	assert.Equal(t, envSecret, ran.GetEnv()["ANTHROPIC_API_KEY"], "the agent runs with the secrets opened")
	assert.JSONEq(t, `{"env":{"E2E_SETTING":"`+settingsSecret+`"}}`, ran.GetClaudeSettingsJson())

	// 4. The same keys after a restart; the signature of the sealing key, randomized, is made
	// again.
	h.stop()
	h.start()
	var again hubloov1.GetMachineResponse
	h.call(http.MethodGet, "/v1/machine", nil, &again)
	assert.Equal(t, keys.GetSigningPublicKey(), again.GetMachine().GetKeys().GetSigningPublicKey())
	assert.Equal(t, keys.GetSealingPublicKey(), again.GetMachine().GetKeys().GetSealingPublicKey())
	assert.True(t, p256.Verify(signing, sealingDigest, again.GetMachine().GetKeys().GetSealingKeySignature()))
	h.stop()

	for _, secret := range []string{envSecret, credentialSecret, settingsSecret} {
		assert.False(t, bytes.Contains(h.seen.Bytes(), []byte(secret)), "a secret left the service through the API or the stream")
		assert.False(t, bytes.Contains(h.logs.Bytes(), []byte(secret)), "a secret was logged")
	}
}
