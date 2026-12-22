// Package api serves the REST routes of the service. The routes are those the services of proto/
// declare with google.api.http; a test checks that both agree.
package api

import (
	"encoding/json"
	"net/http"
	"strings"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/card"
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
	"github.com/hubloo/hubloo/internal/taskrunservice"
	"github.com/hubloo/hubloo/internal/taskservice"
	"github.com/hubloo/hubloo/internal/tool"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/version"
)

// Module provides the handler of each listener: the handler of the socket, named socket, and the
// handler of the network, named network, which needs the Identity named network. The routes of the
// socket, named api, act for the identity the socket resolves; those of the network, named
// api.network, act for the person the handler of the network resolved (identity.Resolved).
var Module = fx.Module("api",
	fx.Provide(
		fx.Annotate(NewHandler, fx.ResultTags(`name:"api"`)),
		fx.Annotate(NewSocketHandler, fx.ParamTags(`name:"api"`), fx.ResultTags(`name:"socket"`)),
		fx.Annotate(NewNetworkHandler,
			fx.ParamTags(`name:"network"`, ``, ``, `name:"api.network"`), fx.ResultTags(`name:"network"`)),
	),
	fx.Module("api.network",
		fx.Decorate(func(identity.Identity) identity.Identity { return identity.Resolved() }),
		fx.Provide(fx.Annotate(NewHandler, fx.ResultTags(`name:"api.network"`))),
	),
)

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
	{Method: http.MethodGet, Path: "/v1/machine/tools"},
	{Method: http.MethodPost, Path: "/v1/machine/tools/{name}/join"},
	{Method: http.MethodGet, Path: "/v1/stream"},
	{Method: http.MethodPost, Path: "/v1/sessions"},
	{Method: http.MethodGet, Path: "/v1/sessions"},
	{Method: http.MethodGet, Path: "/v1/sessions/{session_id}"},
	{Method: http.MethodPatch, Path: "/v1/sessions/{session_id}"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/messages"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/messages/{client_message_id}/withdraw"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/messages/{client_message_id}/send-now"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/interrupt"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/permissions/{request_id}"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/cards/{card_id}/answer"},
	{Method: http.MethodPost, Path: "/v1/sessions/{session_id}/cards/{card_id}/actions/{action_id}"},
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
	{Method: http.MethodGet, Path: "/v1/spaces"},
	{Method: http.MethodPost, Path: "/v1/spaces"},
	{Method: http.MethodPatch, Path: "/v1/spaces/{space_id}"},
	{Method: http.MethodPost, Path: "/v1/spaces/{space_id}/place"},
	{Method: http.MethodDelete, Path: "/v1/spaces/{space_id}"},
	{Method: http.MethodGet, Path: "/v1/spaces/{space_id}/tasks"},
	{Method: http.MethodPost, Path: "/v1/tasks"},
	{Method: http.MethodGet, Path: "/v1/tasks/{task_id}"},
	{Method: http.MethodPatch, Path: "/v1/tasks/{task_id}"},
	{Method: http.MethodPost, Path: "/v1/tasks/{task_id}/place"},
	{Method: http.MethodDelete, Path: "/v1/tasks/{task_id}"},
	{Method: http.MethodPost, Path: "/v1/tasks/{task_id}/criteria"},
	{Method: http.MethodPatch, Path: "/v1/tasks/{task_id}/criteria/{criterion_id}"},
	{Method: http.MethodDelete, Path: "/v1/tasks/{task_id}/criteria/{criterion_id}"},
	{Method: http.MethodPost, Path: "/v1/tasks/{task_id}/comments"},
	{Method: http.MethodPost, Path: "/v1/tasks/{task_id}/artefacts"},
	{Method: http.MethodGet, Path: "/v1/tasks/{task_id}/intention"},
	{Method: http.MethodPost, Path: "/v1/tasks/{task_id}/execution"},
	{Method: http.MethodPost, Path: "/v1/tasks/{task_id}/execution/pause"},
	{Method: http.MethodPost, Path: "/v1/tasks/{task_id}/execution/resume"},
}

// Routes returns the routes the API serves.
func Routes() []Route {
	return append([]Route(nil), routes...)
}

// pairPath is the path of the pairing, served on the network listener alone.
const pairPath = "/v1/pair"

// adminPrefix starts the paths of the administration, served on the socket alone.
const adminPrefix = "/v1/admin/"

// SocketOnly tells whether route is served on the socket alone.
func SocketOnly(route Route) bool {
	return strings.HasPrefix(route.Path, adminPrefix)
}

// NetworkOnly tells whether route is served on the network listener alone.
func NetworkOnly(route Route) bool {
	return route.Method == http.MethodPost && route.Path == pairPath
}

// NewHandler returns the handler of the routes of the API every listener serves, acting for the
// user users resolves; a route of one listener alone answers NOT_FOUND, as an unknown one. It
// marks nothing: the handler of each listener does (NewSocketHandler, NewNetworkHandler).
func NewHandler(
	machines machine.MachineService, tools tool.Tools, events stream.Stream, index search.SearchIndex, users identity.Identity,
	projects project.ProjectRepository, folders project.FolderInspector, sessions sessionservice.SessionService,
	modules module.Runner,
	insp inspector.Inspector, imports importer.Service, disk directory.Disk, keys user.KeyRepository, cards card.Repository, tasks taskservice.TaskService,
	runs taskrunservice.TaskRunService, log zerolog.Logger,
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
	mux.Handle("GET /v1/stream", authenticated(users, enc, events))
	mux.Handle("GET /v1/search", authenticated(users, enc, handleSearch(index, enc)))
	mux.Handle("GET /v1/projects", authenticated(users, enc, handleListProjects(projects, enc)))
	mux.Handle("GET /v1/projects/{project_id}", authenticated(users, enc, handleGetProject(projects, enc)))
	mux.Handle("GET /v1/folders/inspect", authenticated(users, enc, handleInspectFolder(folders, enc)))
	mux.Handle("GET /v1/directories", authenticated(users, enc, handleListDirectories(disk, enc)))
	mux.Handle("GET /v1/machine/tools", authenticated(users, enc, handleListTools(tools, enc)))
	mux.Handle("POST /v1/machine/tools/{name}/join", authenticated(users, enc, handleJoinTool(tools, enc)))
	// The assets of the cards are bytes, served outside the proto services.
	mux.Handle("GET /v1/sessions/{session_id}/assets/{asset_id}", authenticated(users, enc, handleAsset(cards, enc)))
	served := map[string]bool{
		"GET /v1/machine": true, "GET /v1/stream": true, "GET /v1/search": true,
		"GET /v1/projects": true, "GET /v1/projects/{project_id}": true, "GET /v1/folders/inspect": true,
		"GET /v1/directories": true, "GET /v1/machine/tools": true, "POST /v1/machine/tools/{name}/join": true,
	}
	for pattern, handler := range (sessionRoutes{
		enc: enc, identity: users, sessions: sessions, modules: modules, inspector: insp, imports: imports,
	}).handlers() {
		mux.HandleFunc(pattern, handler)
		served[pattern] = true
	}
	routesOfTasks := taskRoutes{tasks: tasks, runs: runs, enc: enc}
	for pattern, handler := range routesOfTasks.handlers() {
		mux.Handle(pattern, authenticated(users, enc, handler))
		served[pattern] = true
	}
	// The file of an artefact is bytes, taken outside the proto services.
	mux.Handle("POST /v1/tasks/{task_id}/artefacts/file", authenticated(users, enc, http.HandlerFunc(routesOfTasks.addFile)))
	for _, pattern := range (historyRoutes{imports: imports, enc: enc}).register(mux, users) {
		served[pattern] = true
	}
	for _, pattern := range (keyRoutes{keys: keys, machines: machines, events: events, enc: enc}).register(mux, users) {
		served[pattern] = true
	}
	for _, route := range routes {
		pattern := route.Method + " " + route.Path
		if served[pattern] || SocketOnly(route) || NetworkOnly(route) {
			continue
		}
		mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
			enc.error(w, r, http.StatusNotImplemented, "NOT_IMPLEMENTED", pattern+" is not served yet")
		})
	}
	mux.HandleFunc("/", enc.notFound)
	return mux
}

// notFound answers a route the handler does not serve.
func (e encoder) notFound(w http.ResponseWriter, r *http.Request) {
	e.error(w, r, http.StatusNotFound, "NOT_FOUND", "no route "+r.Method+" "+r.URL.Path)
}
