package app_test

import (
	"bytes"
	"context"
	"errors"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/app"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/datadir"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/importer"
	"github.com/hubloo/hubloo/internal/inspector"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/runner"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/user"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/internal/workspace"
)

func dataDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "hub")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

func get(t *testing.T, socket, path string) int {
	t.Helper()
	client := http.Client{Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", socket)
		},
	}}
	req, err := http.NewRequestWithContext(t.Context(), http.MethodGet, "http://hubloo"+path, nil)
	require.NoError(t, err)
	resp, err := client.Do(req)
	if err != nil {
		return 0
	}
	_ = resp.Body.Close()
	return resp.StatusCode
}

func TestRunServesTheHealthUntilCancelled(t *testing.T) {
	cfg := config.Config{DataDir: dataDir(t), LogLevel: "info"}
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)

	go func() { done <- app.Run(ctx, cfg, zerolog.Nop()) }()

	require.Eventually(t, func() bool { return get(t, cfg.SocketPath(), "/v1/health") == http.StatusOK }, 5*time.Second, 20*time.Millisecond)
	assert.Equal(t, http.StatusOK, get(t, cfg.SocketPath(), "/v1/search?query=login"))
	cancel()
	require.NoError(t, <-done)
	for _, path := range []string{cfg.KeyPath(), cfg.SigningKeyPath(), cfg.SealingKeyPath(), cfg.DatabasePath()} {
		info, err := os.Stat(path)
		require.NoError(t, err)
		assert.Equal(t, os.FileMode(0o600), info.Mode().Perm(), path)
	}
}

func TestRunFailsWhenTheDatabaseCannotBeRead(t *testing.T) {
	cfg := config.Config{DataDir: dataDir(t)}
	require.NoError(t, os.WriteFile(cfg.DatabasePath(), []byte("not a database"), 0o600))

	err := app.Run(t.Context(), cfg, zerolog.Nop())

	require.ErrorContains(t, err, "open the database")
}

func TestRunServesTheStream(t *testing.T) {
	cfg := config.Config{DataDir: dataDir(t), LogLevel: "info"}
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)
	go func() { done <- app.Run(ctx, cfg, zerolog.Nop()) }()
	require.Eventually(t, func() bool { return get(t, cfg.SocketPath(), "/v1/health") == http.StatusOK }, 5*time.Second, 20*time.Millisecond)
	client := &http.Client{Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", cfg.SocketPath())
		},
	}}

	ws, _, err := websocket.Dial(t.Context(), "ws://hubloo/v1/stream", &websocket.DialOptions{HTTPClient: client})
	require.NoError(t, err)
	typ, data, err := ws.Read(t.Context())
	require.NoError(t, err)
	var frame hubloov1.ServerFrame
	require.NoError(t, proto.Unmarshal(data, &frame))

	assert.Equal(t, websocket.MessageBinary, typ)
	assert.NotEmpty(t, frame.GetHello().GetMachine().GetId())
	// Reading in the background lets the client answer the close of the service as it stops.
	closed := ws.CloseRead(context.WithoutCancel(t.Context()))
	cancel()
	require.NoError(t, <-done)
	<-closed.Done()
}

func TestRunRefusesADataDirectoryAnotherServiceHolds(t *testing.T) {
	cfg := config.Config{DataDir: dataDir(t)}
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)
	go func() { done <- app.Run(ctx, cfg, zerolog.Nop()) }()
	require.Eventually(t, func() bool { return get(t, cfg.SocketPath(), "/v1/health") == http.StatusOK }, 5*time.Second, 20*time.Millisecond)

	err := app.Run(t.Context(), cfg, zerolog.Nop())

	require.ErrorIs(t, err, datadir.ErrServiceRunning)
	require.EqualError(t, err, "another hubloo service is running (SERVICE_RUNNING)", "nothing of the modules")
	assert.Equal(t, http.StatusOK, get(t, cfg.SocketPath(), "/v1/health"), "the first service keeps serving")
	cancel()
	require.NoError(t, <-done)
}

func TestRunTouchesNothingInADataDirectoryAnotherProcessHolds(t *testing.T) {
	cfg := config.Config{DataDir: dataDir(t)}
	lc := fxtest.NewLifecycle(t)
	_, err := datadir.New(lc, cfg)
	require.NoError(t, err)
	lc.RequireStart()
	defer lc.RequireStop()

	err = app.Run(t.Context(), cfg, zerolog.Nop())

	require.ErrorIs(t, err, datadir.ErrServiceRunning)
	require.EqualError(t, err, "another hubloo service is running (SERVICE_RUNNING)")
	entries, err := os.ReadDir(cfg.DataDir)
	require.NoError(t, err)
	require.Len(t, entries, 1, "no key, no database, no socket")
	assert.Equal(t, filepath.Base(cfg.LockPath()), entries[0].Name())
}

func TestRunFailsWhenTheSocketCannotOpen(t *testing.T) {
	dir := dataDir(t)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "hubloo.sock"), nil, 0o600))

	err := app.Run(t.Context(), config.Config{DataDir: dir}, zerolog.Nop())

	require.ErrorContains(t, err, "start the service")
}

// brokenTransport listens on a listener whose every Accept fails.
type brokenTransport struct{}

func (brokenTransport) Listen(context.Context) (net.Listener, error) { return brokenListener{}, nil }
func (brokenTransport) Address() string                              { return "unix:broken" }
func (brokenTransport) Peer(*http.Request) transport.Peer            { return transport.Peer{} }

type brokenListener struct{}

func (brokenListener) Accept() (net.Conn, error) { return nil, errors.New("broken") }
func (brokenListener) Close() error              { return nil }
func (brokenListener) Addr() net.Addr            { return &net.UnixAddr{Name: "broken", Net: "unix"} }

func TestRunFailsWhenTheServerFails(t *testing.T) {
	cfg := config.Config{DataDir: dataDir(t)}

	err := app.Run(t.Context(), cfg, zerolog.Nop(),
		fx.Decorate(func(transport.Transport) transport.Transport { return brokenTransport{} }))

	require.ErrorIs(t, err, app.ErrServiceFailed)
}

func TestServeCommandRefusesAnUnknownLogLevel(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", dataDir(t))
	t.Setenv("LOG_LEVEL", "loud")
	cmd := app.ServeCommand(&bytes.Buffer{})
	cmd.SetContext(t.Context())

	err := cmd.RunE(cmd, nil)

	assert.ErrorContains(t, err, "log level")
}

func TestServeCommandRefusesABadConfiguration(t *testing.T) {
	t.Setenv("LOG_PRETTY", "maybe")
	cmd := app.ServeCommand(&bytes.Buffer{})
	cmd.SetContext(t.Context())

	require.Error(t, cmd.RunE(cmd, nil))
}

func TestServeCommandRunsUntilCancelled(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", dataDir(t))
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	cmd := app.ServeCommand(&bytes.Buffer{})
	cmd.SetContext(ctx)

	require.NoError(t, cmd.RunE(cmd, nil))
}

func TestModulesProvideTheCheckerAndTheLauncher(t *testing.T) {
	var checker compat.Checker
	var launcher runner.Launcher

	err := fx.ValidateApp(app.Modules(config.Config{DataDir: dataDir(t)}, zerolog.Nop()),
		fx.Populate(&checker, &launcher))

	require.NoError(t, err)
}

func TestModulesProvideTheSessionServiceAndItsExecutors(t *testing.T) {
	var (
		sessions  sessionservice.SessionService
		executors executor.Registry
		tools     agenttools.Registry
	)

	err := fx.ValidateApp(app.Modules(config.Config{DataDir: dataDir(t)}, zerolog.Nop()),
		fx.Populate(&sessions, &executors, &tools))

	require.NoError(t, err)
}

func TestModulesProvideTheCards(t *testing.T) {
	var (
		cards card.Cards
		waits *card.Waits
	)

	err := fx.ValidateApp(app.Modules(config.Config{DataDir: dataDir(t)}, zerolog.Nop()), fx.Populate(&cards, &waits))

	require.NoError(t, err)
}

func TestDefaultUserAnswersTheDefaultUserOfTheRepository(t *testing.T) {
	users := usermocks.NewUserRepository(t)
	users.EXPECT().EnsureDefault(mock.Anything).Return(&user.User{ID: "usr_01"}, nil)

	got, err := app.DefaultUser(users)(t.Context())

	require.NoError(t, err)
	assert.Equal(t, "usr_01", got)
}

func TestDefaultUserFailsWhenTheRepositoryFails(t *testing.T) {
	users := usermocks.NewUserRepository(t)
	users.EXPECT().EnsureDefault(mock.Anything).Return(nil, errors.New("disk"))

	_, err := app.DefaultUser(users)(t.Context())

	require.ErrorContains(t, err, "default user")
}

func TestModulesProvideTheWorkspaces(t *testing.T) {
	var repo workspace.GitRepository
	var watcher workspace.Watcher

	err := fx.ValidateApp(app.Modules(config.Config{DataDir: dataDir(t)}, zerolog.Nop()),
		fx.Populate(&repo, &watcher))

	require.NoError(t, err)
}

func TestModulesProvideTheWorksites(t *testing.T) {
	var sites worksite.Sites

	err := fx.ValidateApp(app.Modules(config.Config{DataDir: dataDir(t)}, zerolog.Nop()), fx.Populate(&sites))

	require.NoError(t, err)
}

func TestModulesProvideTheKeysOfThePeople(t *testing.T) {
	var keys user.KeyRepository

	err := fx.ValidateApp(app.Modules(config.Config{DataDir: dataDir(t)}, zerolog.Nop()), fx.Populate(&keys))

	require.NoError(t, err)
}

func TestModulesProvideTheHistory(t *testing.T) {
	var (
		source   history.Source
		watcher  history.Watcher
		sink     history.Sink
		imports  history.Importer
		service  importer.Service
		settings importer.SettingsRepository
	)
	cfg := config.Config{DataDir: dataDir(t), ClaudeProjectsDir: t.TempDir()}

	err := fx.ValidateApp(app.Modules(cfg, zerolog.Nop()),
		fx.Populate(&source, &watcher, &sink, &imports, &service, &settings))

	require.NoError(t, err)
}

func TestServeCommandAppendsTheLogsToTheLogFile(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", dataDir(t))
	home := dataDir(t)
	t.Setenv("HOME", home)
	path := filepath.Join(home, "Logs", "Hubloo", "hubloo.log")
	require.NoError(t, os.MkdirAll(filepath.Dir(path), 0o700))
	require.NoError(t, os.WriteFile(path, []byte("earlier\n"), 0o644))
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	var stderr bytes.Buffer
	cmd := app.ServeCommand(&stderr)
	cmd.SetContext(ctx)
	require.NoError(t, cmd.Flags().Set("log-file", "~/Logs/Hubloo/hubloo.log"))

	require.NoError(t, cmd.RunE(cmd, nil))

	dir, err := os.Stat(filepath.Dir(path))
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o700), dir.Mode().Perm())
	file, err := os.Stat(path)
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o600), file.Mode().Perm())
	content, err := os.ReadFile(path)
	require.NoError(t, err)
	assert.True(t, strings.HasPrefix(string(content), "earlier\n"), "the earlier logs are kept")
	starting := strings.Index(string(content), `"message":"starting"`)
	require.Positive(t, starting, "the new process says it starts")
	assert.Greater(t, strings.Index(string(content), `"message":"stopped"`), starting)
	assert.Empty(t, stderr.String())
}

func TestServeCommandSendsStderrToTheLogFile(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", dataDir(t))
	dir := dataDir(t)
	stderr, err := os.Create(filepath.Join(dir, "stderr"))
	require.NoError(t, err)
	t.Cleanup(func() { _ = stderr.Close() })
	path := filepath.Join(dir, "hubloo.log")
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	cmd := app.ServeCommand(stderr)
	cmd.SetContext(ctx)
	require.NoError(t, cmd.Flags().Set("log-file", path))

	require.NoError(t, cmd.RunE(cmd, nil))
	_, err = stderr.WriteString("panic: after the start\n")
	require.NoError(t, err)

	content, err := os.ReadFile(path)
	require.NoError(t, err)
	assert.Contains(t, string(content), "stopped")
	assert.Contains(t, string(content), "panic: after the start")
	before, err := os.ReadFile(filepath.Join(dir, "stderr"))
	require.NoError(t, err)
	assert.Empty(t, before)
}

func TestServeCommandRotatesALargeLogFile(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", dataDir(t))
	path := filepath.Join(dataDir(t), "hubloo.log")
	require.NoError(t, os.WriteFile(path, make([]byte, app.MaxLogSize+1), 0o600))
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	cmd := app.ServeCommand(&bytes.Buffer{})
	cmd.SetContext(ctx)
	require.NoError(t, cmd.Flags().Set("log-file", path))

	require.NoError(t, cmd.RunE(cmd, nil))

	old, err := os.Stat(path + ".1")
	require.NoError(t, err)
	assert.Equal(t, int64(app.MaxLogSize+1), old.Size())
	current, err := os.Stat(path)
	require.NoError(t, err)
	assert.Less(t, current.Size(), int64(app.MaxLogSize))
}

func TestServeCommandFailsWhenTheLogFileCannotRotate(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", dataDir(t))
	path := filepath.Join(dataDir(t), "hubloo.log")
	require.NoError(t, os.WriteFile(path, make([]byte, app.MaxLogSize+1), 0o600))
	require.NoError(t, os.MkdirAll(filepath.Join(path+".1", "taken"), 0o700))
	cmd := app.ServeCommand(&bytes.Buffer{})
	cmd.SetContext(t.Context())
	require.NoError(t, cmd.Flags().Set("log-file", path))

	err := cmd.RunE(cmd, nil)

	assert.ErrorContains(t, err, "rotate the log file")
}

func TestServeCommandFailsWhenTheLogFileCannotOpen(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", dataDir(t))
	blocker := filepath.Join(dataDir(t), "file")
	require.NoError(t, os.WriteFile(blocker, nil, 0o600))
	cmd := app.ServeCommand(&bytes.Buffer{})
	cmd.SetContext(t.Context())
	require.NoError(t, cmd.Flags().Set("log-file", filepath.Join(blocker, "hubloo.log")))

	err := cmd.RunE(cmd, nil)

	assert.ErrorContains(t, err, "create the directory of the log file")
}

func TestServeCommandFailsWithoutAHomeForTheLogFile(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", dataDir(t))
	t.Setenv("HOME", "")
	cmd := app.ServeCommand(&bytes.Buffer{})
	cmd.SetContext(t.Context())
	require.NoError(t, cmd.Flags().Set("log-file", "~/hubloo.log"))

	err := cmd.RunE(cmd, nil)

	assert.ErrorContains(t, err, "find the home directory")
}

func TestServeCommandFailsWhenTheLogFileIsADirectory(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", dataDir(t))
	cmd := app.ServeCommand(&bytes.Buffer{})
	cmd.SetContext(t.Context())
	require.NoError(t, cmd.Flags().Set("log-file", dataDir(t)))

	err := cmd.RunE(cmd, nil)

	assert.ErrorContains(t, err, "open the log file")
}

func TestModulesProvideTheProjects(t *testing.T) {
	var projects project.ProjectRepository
	var tracker project.Tracker

	err := fx.ValidateApp(app.Modules(config.Config{DataDir: dataDir(t)}, zerolog.Nop()),
		fx.Populate(&projects, &tracker))

	require.NoError(t, err)
}

func TestModulesProvideTheInspector(t *testing.T) {
	var insp inspector.Inspector

	err := fx.ValidateApp(app.Modules(config.Config{DataDir: dataDir(t)}, zerolog.Nop()), fx.Populate(&insp))

	require.NoError(t, err)
}
