package colony_test

import (
	"context"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/worksite/colony"
)

// serveColony serves version as the answer of GET /v1/version of a service of Colony on a new
// root, and returns the root.
func serveColony(t *testing.T, version string) string {
	t.Helper()
	// A Unix socket needs a short path, which the temporary directory of macOS is not.
	root, err := os.MkdirTemp("/tmp", "colony")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(root) })
	require.NoError(t, os.Mkdir(filepath.Join(root, "colony"), 0o700))
	listener, err := (&net.ListenConfig{}).Listen(t.Context(), "unix", filepath.Join(root, "colony", "colony.sock"))
	require.NoError(t, err)
	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/version", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(version))
	})
	server := &http.Server{Handler: mux, ReadHeaderTimeout: timeout}
	go func() { _ = server.Serve(listener) }()
	t.Cleanup(func() { _ = server.Close() })
	return root
}

func TestConnectClientReadsTheVersionOfTheRootOfTheUser(t *testing.T) {
	t.Parallel()
	root := serveColony(t, `{"version":"v0.1.0","api_versions":["v1"]}`)
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=/elsewhere", "COLONY_ROOT=" + root})
	require.NoError(t, err)

	version, err := service.Version(t.Context())

	require.NoError(t, err)
	assert.Equal(t, colony.Version{Version: "v0.1.0", APIs: []string{"v1"}}, version,
		"this client gives no environments yet")
}

func TestConnectClientOfAnIncompatibleColony(t *testing.T) {
	t.Parallel()
	root := serveColony(t, `{"version":"v9.0.0","api_versions":["v2"]}`)
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=" + root})
	require.NoError(t, err)

	version, err := service.Version(t.Context())

	require.ErrorIs(t, err, colony.ErrIncompatibleAPI)
	assert.Equal(t, "v9.0.0", version.Version)
}

func TestConnectClientOfAColonyNotRunning(t *testing.T) {
	t.Parallel()
	root, err := os.MkdirTemp("/tmp", "colony")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(root) })
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=" + root})
	require.NoError(t, err)

	_, err = service.Version(t.Context())

	assert.ErrorIs(t, err, colony.ErrUnreachable, "without a program, nothing starts it")
}

func TestConnectClientOfARootColonyRefuses(t *testing.T) {
	t.Parallel()
	_, err := colony.ConnectClient("", []string{"COLONY_ROOT=relative/root"})

	assert.ErrorIs(t, err, colony.ErrUnreachable)
}

func TestTheClientGivesNoEnvironmentsYet(t *testing.T) {
	t.Parallel()
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=/tmp/none"})
	require.NoError(t, err)

	_, err = service.AddRepository(t.Context(), "git@github.com:acme/shop.git")
	require.ErrorIs(t, err, colony.ErrIncompatibleAPI)
	_, err = service.CreateEnvironment(t.Context(), colony.NewEnvironment{Name: "ses-one"})
	require.ErrorIs(t, err, colony.ErrIncompatibleAPI)
	_, err = service.Environment(t.Context(), "ses-one")
	require.ErrorIs(t, err, colony.ErrIncompatibleAPI)
	require.ErrorIs(t, service.RemoveEnvironment(t.Context(), "ses-one", false), colony.ErrIncompatibleAPI)
	service.Close()
}

// serveEvents serves a service of Colony on a new root whose events are lines, written one by one,
// and returns the root.
func serveEvents(t *testing.T, lines ...string) string {
	t.Helper()
	root, err := os.MkdirTemp("/tmp", "colony")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(root) })
	require.NoError(t, os.Mkdir(filepath.Join(root, "colony"), 0o700))
	listener, err := (&net.ListenConfig{}).Listen(t.Context(), "unix", filepath.Join(root, "colony", "colony.sock"))
	require.NoError(t, err)
	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/version", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"version":"v0.1.0","api_versions":["v1"]}`))
	})
	mux.HandleFunc("GET /v1/events", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/x-ndjson")
		for _, line := range lines {
			_, _ = w.Write([]byte(line + "\n"))
		}
	})
	server := &http.Server{Handler: mux, ReadHeaderTimeout: timeout}
	go func() { _ = server.Serve(listener) }()
	t.Cleanup(func() { _ = server.Close() })
	return root
}

func TestConnectClientReadsTheEventsOfTheRuns(t *testing.T) {
	t.Parallel()
	root := serveEvents(t,
		`{"hello":{"version":"v0.1.0","started":"2026-12-04T08:00:00Z"}}`,
		`{"event":{"time":"2026-12-04T09:01:00Z","run_started":{"run":{"id":"r1","environment":"env-a","command":"test"}}}}`,
		`{"event":{"time":"2026-12-04T09:01:00Z","environment_created":{"environment":{"name":"env-b","repository":"acme/shop"}}}}`,
		`{"event":{"queue_snapshot":{"running":[{"id":"r1","environment":"env-a","command":"test"}],"waiting":[{"id":"r2","environment":"env-b","command":"lint"}]}}}`,
		`{"event":{"time":"2026-12-04T09:02:00Z","run_ended":{"run":{"id":"r1","environment":"env-a","command":"test"}}}}`,
		`{"dropped":{}}`,
	)
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=" + root})
	require.NoError(t, err)

	events, err := service.Events(t.Context())
	require.NoError(t, err)
	defer func() { assert.NoError(t, events.Close()) }()

	assert.Equal(t, time.Date(2026, 12, 4, 8, 0, 0, 0, time.UTC), events.Started())
	started, err := events.Next()
	require.NoError(t, err)
	assert.Equal(t, colony.Event{
		Kind: colony.EventRunStarted, Time: time.Date(2026, 12, 4, 9, 1, 0, 0, time.UTC),
		Run: colony.Run{ID: "r1", Environment: "env-a", Command: "test"},
	}, started)
	snapshot, err := events.Next()
	require.NoError(t, err, "an environment created says nothing of the runs")
	assert.Equal(t, colony.Event{
		Kind: colony.EventQueue, Running: []colony.Run{{ID: "r1", Environment: "env-a", Command: "test"}},
		Waiting: []colony.Run{{ID: "r2", Environment: "env-b", Command: "lint"}},
	}, snapshot, "an event without a time has none")
	ended, err := events.Next()
	require.NoError(t, err)
	assert.Equal(t, colony.EventRunEnded, ended.Kind)
	_, err = events.Next()
	assert.ErrorIs(t, err, colony.ErrDropped)
}

func TestConnectClientEventsOfAServiceThatWentAway(t *testing.T) {
	t.Parallel()
	root := serveEvents(t, `{"hello":{"version":"v0.1.0"}}`)
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=" + root})
	require.NoError(t, err)
	events, err := service.Events(t.Context())
	require.NoError(t, err)
	defer func() { _ = events.Close() }()

	_, err = events.Next()

	assert.True(t, events.Started().IsZero(), "a hello that says no start")
	assert.ErrorIs(t, err, colony.ErrUnreachable)
}

func TestConnectClientEventsOfAColonyNotRunning(t *testing.T) {
	t.Parallel()
	root, err := os.MkdirTemp("/tmp", "colony")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(root) })
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=" + root})
	require.NoError(t, err)

	_, err = service.Events(t.Context())

	assert.ErrorIs(t, err, colony.ErrUnreachable)
}

func TestConnectClientEventsOfAContextEnded(t *testing.T) {
	t.Parallel()
	root := serveColony(t, `{"version":"v0.1.0","api_versions":["v1"]}`)
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=" + root})
	require.NoError(t, err)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	_, err = service.Events(ctx)

	require.ErrorIs(t, err, context.Canceled)
	assert.NotErrorIs(t, err, colony.ErrUnreachable, "a subscription given up says nothing of the service")
}
