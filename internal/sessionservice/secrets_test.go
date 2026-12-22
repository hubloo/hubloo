package sessionservice_test

import (
	"context"
	"database/sql"
	"errors"
	"path/filepath"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/bus/memory"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	menusqlite "github.com/hubloo/hubloo/internal/menu/sqlite"
	"github.com/hubloo/hubloo/internal/serverkey"
	serverkeyfile "github.com/hubloo/hubloo/internal/serverkey/file"
	serverkeymocks "github.com/hubloo/hubloo/internal/serverkey/mocks"
	"github.com/hubloo/hubloo/internal/serverkey/serverkeytest"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/sessionservice"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

// appSecrets are the secrets the app seals in the tests.
var appSecrets = &hubloov1.SessionSecrets{
	Env:                map[string]string{"ANTHROPIC_API_KEY": "sk-sealed"},
	Credentials:        map[string]string{"github": "gho_sealed"},
	ClaudeSettingsJson: `{"model":"opus"}`,
}

// sealFor seals plaintext for the sealing key of keys with info, as the app does.
func sealFor(t *testing.T, keys serverkey.ServerKey, info string, plaintext []byte) []byte {
	t.Helper()
	public, err := keys.Keys(t.Context())
	require.NoError(t, err)
	sealed, err := serverkeytest.Seal(public.GetSealingPublicKey(), info, plaintext)
	require.NoError(t, err)
	return sealed
}

// seal seals secrets for the service of e, as the app does.
func (e *env) seal(t *testing.T, secrets *hubloov1.SessionSecrets) []byte {
	t.Helper()
	plaintext, err := proto.Marshal(secrets)
	require.NoError(t, err)
	return sealFor(t, e.keys, sessionservice.SecretsInfo, plaintext)
}

// requireOpened checks that settings hold appSecrets in clear and no sealed secrets.
func requireOpened(t *testing.T, settings *hubloov1.SessionSettings) {
	t.Helper()
	assert.Equal(t, appSecrets.GetEnv(), settings.GetEnv())
	assert.Equal(t, appSecrets.GetCredentials(), settings.GetCredentials())
	assert.Equal(t, appSecrets.GetClaudeSettingsJson(), settings.GetClaudeSettingsJson())
	assert.Empty(t, settings.GetSealedSecrets())
}

func TestCreateOpensTheSecretsTheAppSealed(t *testing.T) {
	e := newEnv(t)
	settings := &hubloov1.SessionSettings{Model: "opus", PermissionMode: "plan", SealedSecrets: e.seal(t, appSecrets)}

	created, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "hello", ClientMessageId: "msg_1", Settings: settings,
	})

	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)
	e.exec.next(t)
	spec := e.exec.spec(0).Settings
	assert.Equal(t, appSecrets.GetEnv(), spec.GetEnv(), "the agent runs with the secrets opened")
	assert.Equal(t, appSecrets.GetClaudeSettingsJson(), spec.GetClaudeSettingsJson())
	assert.Equal(t, "opus", spec.GetModel())
	stored, err := e.sessions.Get(t.Context(), e.owner, created.GetId())
	require.NoError(t, err)
	requireOpened(t, stored.GetSettings())
	assert.Equal(t, "plan", stored.GetSettings().GetPermissionMode())
	assert.Equal(t, "gho_sealed", e.inspector.session(created.GetId()).GetSettings().GetCredentials()["github"])
	assert.Equal(t, map[string]string{"ANTHROPIC_API_KEY": ""}, created.GetSettings().GetEnv(), "the answer is redacted")
	assert.Empty(t, created.GetSettings().GetSealedSecrets())
	assert.NotEmpty(t, settings.GetSealedSecrets(), "the request is left as it is")
}

func TestCreateRefusesSecretsBothSealedAndInClear(t *testing.T) {
	e := newEnv(t)
	sealed := e.seal(t, appSecrets)

	for name, settings := range map[string]*hubloov1.SessionSettings{
		"a variable":               {SealedSecrets: sealed, Env: map[string]string{"ANTHROPIC_API_KEY": "sk-clear"}},
		"a variable without value": {SealedSecrets: sealed, Env: map[string]string{"ANTHROPIC_API_KEY": ""}},
		"a token":                  {SealedSecrets: sealed, Credentials: map[string]string{"github": "gho_clear"}},
		"the settings of Claude":   {SealedSecrets: sealed, ClaudeSettingsJson: "{}"},
	} {
		_, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work, Settings: settings})

		require.ErrorIs(t, err, sessionservice.ErrInvalidArgument, name)
		require.ErrorContains(t, err, "both sealed and in clear", name)
	}
	assert.Zero(t, e.exec.count())
}

func TestCreateRefusesSealedSecretsThatDoNotOpen(t *testing.T) {
	e := newEnv(t)
	plaintext, err := proto.Marshal(appSecrets)
	require.NoError(t, err)
	other := serverkeyfile.New(filepath.Join(t.TempDir(), "signing-key.pem"), filepath.Join(t.TempDir(), "sealing-key.pem"))

	for name, sealed := range map[string][]byte{
		"not sealed":          []byte("garbage"),
		"for another service": sealFor(t, other, sessionservice.SecretsInfo, plaintext),
		"with another info":   sealFor(t, e.keys, "hubloo-other-v1", plaintext),
		"no secrets inside":   sealFor(t, e.keys, sessionservice.SecretsInfo, []byte{0xff, 0xff, 0xff}),
	} {
		_, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
			Cwd: work, Settings: &hubloov1.SessionSettings{SealedSecrets: sealed},
		})

		require.ErrorIs(t, err, sessionservice.ErrInvalidArgument, name)
	}
	assert.Zero(t, e.exec.count())
}

func TestCreateKeepsSecretsSentInClearOnTheSocket(t *testing.T) {
	e := newEnv(t)

	created, err := e.service.Create(identity.WithLocal(t.Context()), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Settings: &hubloov1.SessionSettings{
			Env: appSecrets.GetEnv(), Credentials: appSecrets.GetCredentials(), ClaudeSettingsJson: appSecrets.GetClaudeSettingsJson(),
		},
	})

	require.NoError(t, err)
	stored, err := e.sessions.Get(t.Context(), e.owner, created.GetId())
	require.NoError(t, err)
	requireOpened(t, stored.GetSettings())
}

// A request not marked local, from the network listener or from code that forgot the mark, never
// gives a secret in clear: it seals them.
func TestCreateRefusesSecretsInClearFromARequestNotMarkedLocal(t *testing.T) {
	e := newEnv(t)

	for name, settings := range map[string]*hubloov1.SessionSettings{
		"a variable":             {Env: map[string]string{"ANTHROPIC_API_KEY": "sk-clear"}},
		"a variable named only":  {Env: map[string]string{"ANTHROPIC_API_KEY": ""}},
		"a token":                {Credentials: map[string]string{"github": "gho_clear"}},
		"the settings of Claude": {ClaudeSettingsJson: "{}"},
	} {
		_, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: work, Settings: settings})

		require.ErrorIs(t, err, sessionservice.ErrInvalidArgument, name)
		require.ErrorContains(t, err, "on the socket only", name)
	}
	assert.Zero(t, e.exec.count())

	_, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Settings: &hubloov1.SessionSettings{Model: "opus"},
	})
	require.NoError(t, err, "settings without secrets need no mark")
}

func TestSendGivesAnImportedSessionTheSecretsTheAppSealed(t *testing.T) {
	e := newEnv(t)
	imported, _ := e.imported(t, nil)

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: imported.GetId(), Text: "go on",
		Settings: &hubloov1.SessionSettings{Model: "claude-haiku", SealedSecrets: e.seal(t, appSecrets)},
	}))

	e.exec.next(t)
	assert.Equal(t, appSecrets.GetEnv(), e.exec.spec(0).Settings.GetEnv())
	stored, err := e.sessions.Get(t.Context(), e.owner, imported.GetId())
	require.NoError(t, err)
	requireOpened(t, stored.GetSettings())
	assert.Equal(t, "claude-haiku", stored.GetSettings().GetModel())
}

func TestSendRefusesSealedSecretsItCannotTake(t *testing.T) {
	e := newEnv(t)
	imported, imports := e.imported(t, nil)

	for name, settings := range map[string]*hubloov1.SessionSettings{
		"not sealed":          {SealedSecrets: []byte("garbage")},
		"also in clear":       {SealedSecrets: e.seal(t, appSecrets), Env: map[string]string{"A": "b"}},
		"invalid once opened": {SealedSecrets: e.seal(t, appSecrets), Effort: "huge"},
		"in clear":            {Env: map[string]string{"A": "b"}},
	} {
		err := e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
			SessionId: imported.GetId(), Text: "go on", ClientMessageId: "msg_1", Settings: settings,
		})

		require.ErrorIs(t, err, sessionservice.ErrInvalidArgument, name)
	}
	assert.Zero(t, e.exec.count())
	_, err := imports.Get(t.Context(), e.owner, imported.GetId())
	require.NoError(t, err, "the import still owns the session")
}

func TestCreateFailsWhenTheKeysCannotOpen(t *testing.T) {
	opener := serverkeymocks.NewOpener(t)
	opener.EXPECT().Open(mock.Anything, []byte("sealed"), sessionservice.SecretsInfo).Return(nil, errors.New("exposed"))
	svc := serviceWithOpener(t, sqlitetest.Open(t), opener)

	_, err := svc.Create(t.Context(), "usr_1", &hubloov1.CreateSessionRequest{
		Cwd: work, Settings: &hubloov1.SessionSettings{SealedSecrets: []byte("sealed")},
	})

	require.ErrorContains(t, err, "open the sealed secrets")
	require.NotErrorIs(t, err, sessionservice.ErrInvalidArgument)
}

// serviceWithOpener returns a session service over db whose secrets open with opener.
func serviceWithOpener(t *testing.T, db *sql.DB, opener serverkey.Opener) sessionservice.SessionService {
	t.Helper()
	svc := sessionservice.NewSessionService(storesqlite.New(db, zerolog.Nop()), memory.New(memory.Buffer), sessionsqlite.New(db),
		itemsqlite.New(db, zerolog.Nop()), usersqlite.New(db), executor.NewRegistry(nil), fakeMachine{}, opener,
		&fakeWatcher{live: map[string]bool{}}, newFakeInspector(), newFakeTracker(), sessionservice.NewCompletions(),
		card.NewWaits(), menusqlite.New(db), &fakeClaims{}, newFakeSites(), &fakeTasks{}, &fakeTaskFolders{}, zerolog.Nop())
	t.Cleanup(func() { _ = svc.Shutdown(context.Background()) })
	return svc
}
