// Package api serves the REST routes of the service. The routes are those the services of proto/
// declare with google.api.http; a test checks that both agree.
package api

import (
	"encoding/json"
	"net/http"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/directory"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/importer"
	"github.com/hubloo/hubloo/internal/inspector"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/search"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/stream"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/version"
)

// Module provides the HTTP handler of the API.
var Module = fx.Module("api", fx.Provide(
	fx.Annotate(NewHandler, fx.ResultTags(`name:"api"`)),
	fx.Annotate(NewSocketHandler, fx.ParamTags(`name:"api"`)),
))

// NewSocketHandler returns the handler of the Unix socket: api, every request marked as one of the
// local user. Only the socket is served by it.
func NewSocketHandler(api http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		api.ServeHTTP(w, r.WithContext(identity.WithLocal(r.Context())))
	})
}

// Health is the answer of GET /v1/health.
type Health struct {
	Status  string `json:"status"`
	Version string `json:"version"`
	Commit  string `json:"commit"`
}

// Route is a method and a path pattern the API serves.
type Route struct {
	Method string
	Path   string
}

// routes are the routes of the API, in the patterns of the proto annotations. A route not served yet
// answers 501 NOT_IMPLEMENTED.
var routes = []Route{
	{Method: http.MethodGet, Path: "/v1/machine"},
	{Method: http.MethodGet, Path: "/v1/stream"},
	{Method: http.MethodPost, Path: "/v1/sessions"},
	{Method: http.MethodGet, Path: "/v1/sessions"},
	{Method: http.MethodGet, Path: "/v1/sessions/{session_id}"},
	{Method: http.MethodPatch, Path: "/v1/sessions/{session_id}"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/messages"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/messages/{client_message_id}/withdraw"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/interrupt"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/permissions/{request_id}"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/read"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/archive"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/unarchive"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/stop"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/complete"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/duplicate"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/delete"},
	{Method: http.MethodGet, Path: "/v1/sessions/{session_id}/items"},
	{Method: http.MethodGet, Path: "/v1/sessions/{session_id}/modules"},
	{Method: http.MethodGet, Path: "/v1/sessions/{session_id}/models"},
	{Method: http.MethodGet, Path: "/v1/sessions/{session_id}/commands"},
	{Method: http.MethodGet, Path: "/v1/sessions/{session_id}/files"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/rewind"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/fork"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/modules/{module_id}/actions/{action_id}"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/view"},
	{Method: http.MethodGet, Path: "/v1/search"},
	{Method: http.MethodGet, Path: "/v1/projects"},
	{Method: http.MethodGet, Path: "/v1/projects/{project_id}"},
	{Method: http.MethodGet, Path: "/v1/folders/inspect"},
	{Method: http.MethodGet, Path: "/v1/history/settings"},
	{Method: http.MethodPatch, Path: "/v1/history/settings"},
	{Method: http.MethodGet, Path: "/v1/history/progress"},
	{Method: http.MethodGet, Path: "/v1/directories"},
	{Method: http.MethodPost, Path: "/v1/pair"},
	{Method: http.MethodGet, Path: "/v1/keys"},
	{Method: http.MethodPost, Path: "/v1/keys"},
	{Method: http.MethodDelete, Path: "/v1/keys/{key_id}"},
	{Method: http.MethodPost, Path: "/v1/admin/pairings"},
	{Method: http.MethodGet, Path: "/v1/admin/pairings/{code_id}"},
	{Method: http.MethodDelete, Path: "/v1/admin/pairings/{code_id}"},
	{Method: http.MethodGet, Path: "/v1/admin/users"},
	{Method: http.MethodDelete, Path: "/v1/admin/users/{user_id}"},
}

// Routes returns the routes the API serves.
func Routes() []Route {
	return append([]Route(nil), routes...)
}

// NewHandler returns the handler serving every route of the API. The routes of a user act for the
// one users resolves.
func NewHandler(
	machines machine.MachineService, events stream.Stream, index search.SearchIndex, users identity.Identity,
	projects project.ProjectRepository, folders project.FolderInspector, sessions sessionservice.SessionService,
	modules module.Runner,
	insp inspector.Inspector, imports importer.Service, disk directory.Disk, keys user.KeyRepository, log zerolog.Logger,
) http.Handler {
	enc := encoder{log: log}
	mux := http.NewServeMux()
	// The health answers before anything else, for the process managers and `hubloo doctor`: plain
	// JSON outside the proto services.
	mux.HandleFunc("GET /v1/health", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", contentTypeJSON)
		if err := json.NewEncoder(w).Encode(Health{Status: "ok", Version: version.Version, Commit: version.Commit}); err != nil {
			log.Warn().Err(err).Msg("write the health")
		}
	})
	mux.HandleFunc("GET /v1/machine", func(w http.ResponseWriter, r *http.Request) {
		got, err := machines.Get(r.Context())
		if err != nil {
			log.Error().Err(err).Msg("read the machine")
			enc.error(w, r, http.StatusInternalServerError, "INTERNAL", "the machine cannot be read")
			return
		}
		enc.message(w, r, http.StatusOK, &hubloov1.GetMachineResponse{Machine: got})
	})
	mux.Handle("GET /v1/stream", events)
	mux.Handle("GET /v1/search", authenticated(users, enc, handleSearch(index, enc)))
	mux.Handle("GET /v1/projects", authenticated(users, enc, handleListProjects(projects, enc)))
	mux.Handle("GET /v1/projects/{project_id}", authenticated(users, enc, handleGetProject(projects, enc)))
	mux.Handle("GET /v1/folders/inspect", authenticated(users, enc, handleInspectFolder(folders, enc)))
	mux.Handle("GET /v1/directories", authenticated(users, enc, handleListDirectories(disk, enc)))
	served := map[string]bool{
		"GET /v1/machine": true, "GET /v1/stream": true, "GET /v1/search": true,
		"GET /v1/projects": true, "GET /v1/projects/{project_id}": true, "GET /v1/folders/inspect": true,
		"GET /v1/directories": true,
	}
	for pattern, handler := range (sessionRoutes{
		enc: enc, identity: users, sessions: sessions, modules: modules, inspector: insp, imports: imports,
	}).handlers() {
		mux.HandleFunc(pattern, handler)
		served[pattern] = true
	}
	for _, pattern := range (historyRoutes{imports: imports, enc: enc}).register(mux, users) {
		served[pattern] = true
	}
	for _, pattern := range (keyRoutes{keys: keys, machines: machines, events: events, enc: enc}).register(mux, users) {
		served[pattern] = true
	}
	for _, route := range routes {
		pattern := route.Method + " " + route.Path
		if served[pattern] {
			continue
		}
		mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
			enc.error(w, r, http.StatusNotImplemented, "NOT_IMPLEMENTED", pattern+" is not served yet")
		})
	}
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		enc.error(w, r, http.StatusNotFound, "NOT_FOUND", "no route "+r.Method+" "+r.URL.Path)
	})
	return mux
}
