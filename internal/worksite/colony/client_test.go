package colony_test

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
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
	return serveColonyWith(t, version, nil)
}

// serveColonyWith is serveColony whose mux route adds more routes.
func serveColonyWith(t *testing.T, version string, route func(mux *http.ServeMux)) string {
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
	if route != nil {
		route(mux)
	}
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
		"a service that does not serve the environments gives none")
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

// answer writes a JSON answer of the service of Colony.
func answer(w http.ResponseWriter, status int, body string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_, _ = w.Write([]byte(body))
}

// compact reads a JSON body without its spaces, which protojson varies on purpose.
func compact(r *http.Request) string {
	body, _ := io.ReadAll(r.Body)
	var out bytes.Buffer
	if err := json.Compact(&out, body); err != nil {
		return string(body)
	}
	return out.String()
}

// environments serves the environments of a service of Colony that knows ses-one of acme/shop, and
// records what it was asked.
func environments(asked *[]string) func(mux *http.ServeMux) {
	env := `{"name":"ses-one","repository":"acme/shop","state":"ready",` +
		`"checkouts":[{"repository":"acme/shop","path":"/colony/envs/ses-one","branch":"colony/ses-one"}]}`
	return func(mux *http.ServeMux) {
		mux.HandleFunc("GET /v1/environments", func(w http.ResponseWriter, _ *http.Request) {
			answer(w, http.StatusOK, `{"environments":[`+env+`]}`)
		})
		mux.HandleFunc("POST /v1/repositories", func(w http.ResponseWriter, r *http.Request) {
			*asked = append(*asked, "add "+compact(r))
			answer(w, http.StatusConflict, `{"code":"REPOSITORY_EXISTS","message":"acme/shop is cloned already"}`)
		})
		mux.HandleFunc("POST /v1/environments", func(w http.ResponseWriter, r *http.Request) {
			body := compact(r)
			*asked = append(*asked, "create "+body)
			switch {
			case strings.Contains(body, `"from"`):
				answer(w, http.StatusNotFound, `{"code":"ENV_NOT_FOUND","message":"no environment gone-one"}`)
			case strings.Contains(body, `"base"`):
				answer(w, http.StatusBadRequest, `{"code":"INVALID_BASE","message":"origin has no branch https://token@example.com"}`)
			case strings.Contains(body, `"shed"`):
				answer(w, http.StatusConflict, `{"code":"PORTS_TAKEN","message":"no ports left"}`)
			default:
				answer(w, http.StatusOK, `{"environment":`+env+`}`)
			}
		})
		mux.HandleFunc("GET /v1/environments/{name}", func(w http.ResponseWriter, r *http.Request) {
			if r.PathValue("name") != "ses-one" {
				answer(w, http.StatusNotFound, `{"code":"ENV_NOT_FOUND","message":"no environment"}`)
				return
			}
			answer(w, http.StatusOK, `{"environment":`+env+`}`)
		})
		mux.HandleFunc("DELETE /v1/environments/{name}", func(w http.ResponseWriter, r *http.Request) {
			*asked = append(*asked, "remove "+r.PathValue("name")+" "+r.URL.RawQuery)
			if r.URL.Query().Get("discard") == "true" {
				answer(w, http.StatusOK, `{}`)
				return
			}
			answer(w, http.StatusConflict, `{"code":"UNPUSHED_WORK","message":"colony/ses-one holds 2 commits"}`)
		})
	}
}

func TestTheClientGivesTheEnvironmentsOfTheService(t *testing.T) {
	t.Parallel()
	var asked []string
	root := serveColonyWith(t, `{"version":"v0.2.0","api_versions":["v1"]}`, environments(&asked))
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=" + root})
	require.NoError(t, err)
	defer service.Close()

	version, err := service.Version(t.Context())
	require.NoError(t, err)
	assert.True(t, version.Environments)

	repository, err := service.AddRepository(t.Context(), "git@github.com:Acme/Shop.git")
	require.NoError(t, err, "a repository Colony has already is no error")
	assert.Equal(t, "acme/shop", repository)
	_, err = service.AddRepository(t.Context(), "/a/local/folder")
	require.ErrorIs(t, err, colony.ErrNoRepository)

	env, err := service.CreateEnvironment(t.Context(), colony.NewEnvironment{Name: "ses-one", Repository: "acme/shop"})
	require.NoError(t, err)
	assert.Equal(t, colony.Environment{
		Name: "ses-one", Repository: "acme/shop", Branch: "colony/ses-one", Path: "/colony/envs/ses-one",
	}, env)
	_, err = service.CreateEnvironment(t.Context(), colony.NewEnvironment{Name: "ses-two", Repository: "acme/shop", From: "gone-one"})
	require.ErrorIs(t, err, colony.ErrEnvironmentNotFound)
	_, err = service.CreateEnvironment(t.Context(), colony.NewEnvironment{Name: "ses-two", Repository: "acme/shop", Base: "feat/x"})
	require.ErrorIs(t, err, colony.ErrBranchNotFound)
	assert.NotContains(t, err.Error(), "token", "the code of the service, never its sentence")
	_, err = service.CreateEnvironment(t.Context(), colony.NewEnvironment{Name: "shed", Repository: "acme/shop"})
	require.ErrorIs(t, err, colony.ErrRefused)
	assert.Contains(t, err.Error(), "PORTS_TAKEN")

	got, err := service.Environment(t.Context(), "ses-one")
	require.NoError(t, err)
	assert.Equal(t, "/colony/envs/ses-one", got.Path)
	_, err = service.Environment(t.Context(), "ses-gone")
	require.ErrorIs(t, err, colony.ErrEnvironmentNotFound)

	require.ErrorIs(t, service.RemoveEnvironment(t.Context(), "ses-one", false), colony.ErrUnpushedWork)
	require.NoError(t, service.RemoveEnvironment(t.Context(), "ses-one", true))
	assert.Equal(t, []string{
		`add {"repository":"acme/shop","url":"git@github.com:Acme/Shop.git"}`,
		`create {"repository":"acme/shop","name":"ses-one"}`,
		`create {"repository":"acme/shop","name":"ses-two","from":"gone-one"}`,
		`create {"repository":"acme/shop","name":"ses-two","base":"feat/x"}`,
		`create {"repository":"acme/shop","name":"shed"}`,
		"remove ses-one ", "remove ses-one discard=true",
	}, asked)
}

func TestTheClientOfAServiceThatWentAway(t *testing.T) {
	t.Parallel()
	root, err := os.MkdirTemp("/tmp", "colony")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(root) })
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=" + root})
	require.NoError(t, err)

	_, err = service.Environment(t.Context(), "ses-one")
	require.ErrorIs(t, err, colony.ErrUnreachable)
	_, err = service.CreateEnvironment(t.Context(), colony.NewEnvironment{Name: "ses-one"})
	require.ErrorIs(t, err, colony.ErrUnreachable)
	require.ErrorIs(t, service.RemoveEnvironment(t.Context(), "ses-one", false), colony.ErrUnreachable)
	_, err = service.AddRepository(t.Context(), "git@github.com:acme/shop.git")
	require.ErrorIs(t, err, colony.ErrUnreachable)
}

func TestTheVersionOfAServiceWhoseEnvironmentsFail(t *testing.T) {
	t.Parallel()
	root := serveColonyWith(t, `{"version":"v0.2.0","api_versions":["v1"]}`, func(mux *http.ServeMux) {
		mux.HandleFunc("GET /v1/environments", func(w http.ResponseWriter, _ *http.Request) {
			answer(w, http.StatusInternalServerError, `{"code":"INTERNAL","message":"registry unreadable"}`)
		})
	})
	service, err := colony.ConnectClient("", []string{"COLONY_ROOT=" + root})
	require.NoError(t, err)

	_, err = service.Version(t.Context())

	require.ErrorIs(t, err, colony.ErrUnreachable)
}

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
