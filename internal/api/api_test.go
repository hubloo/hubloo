package api_test

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"slices"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/genproto/googleapis/api/annotations"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protoreflect"
	"google.golang.org/protobuf/reflect/protoregistry"

	adminmocks "github.com/hubloo/hubloo/internal/admin/mocks"
	"github.com/hubloo/hubloo/internal/api"
	cardmocks "github.com/hubloo/hubloo/internal/card/mocks"
	directorymocks "github.com/hubloo/hubloo/internal/directory/mocks"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	importermocks "github.com/hubloo/hubloo/internal/importer/mocks"
	inspectormocks "github.com/hubloo/hubloo/internal/inspector/mocks"
	"github.com/hubloo/hubloo/internal/machine/mocks"
	modulemocks "github.com/hubloo/hubloo/internal/module/mocks"
	pairingmocks "github.com/hubloo/hubloo/internal/pairing/mocks"
	projectmocks "github.com/hubloo/hubloo/internal/project/mocks"
	searchmocks "github.com/hubloo/hubloo/internal/search/mocks"
	sessionmocks "github.com/hubloo/hubloo/internal/sessionservice/mocks"
	streammocks "github.com/hubloo/hubloo/internal/stream/mocks"
	runmocks "github.com/hubloo/hubloo/internal/taskrunservice/mocks"
	taskmocks "github.com/hubloo/hubloo/internal/taskservice/mocks"
	toolmocks "github.com/hubloo/hubloo/internal/tool/mocks"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
)

var studio = &hubloov1.Machine{Id: "mch_01", Name: "studio", Os: "darwin", Arch: "arm64", Version: "dev", ApiVersions: []string{"v1"}}

func get(t *testing.T, machines *mocks.MachineService, path, accept string) *httptest.ResponseRecorder {
	t.Helper()
	return serve(t, api.NewHandler(machines, toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t), defaultUser,
		projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t),
		sessionmocks.NewSessionService(t), modulemocks.NewRunner(t), inspectormocks.NewInspector(t), importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop()), path, accept)
}

func serve(t *testing.T, handler http.Handler, path, accept string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequestWithContext(t.Context(), http.MethodGet, path, nil)
	if accept != "" {
		req.Header.Set("Accept", accept)
	}
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	return rec
}

func TestHealthAnswersTheBuild(t *testing.T) {
	rec := get(t, mocks.NewMachineService(t), "/v1/health", "")

	assert.Equal(t, http.StatusOK, rec.Code)
	var health api.Health
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &health))
	assert.Equal(t, api.Health{Status: "ok", Version: "dev", Commit: "dev"}, health)
}

func TestMachineAnswersJSONByDefault(t *testing.T) {
	machines := mocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(studio, nil)

	rec := get(t, machines, "/v1/machine", "")

	assert.Equal(t, http.StatusOK, rec.Code)
	assert.Equal(t, "application/json", rec.Header().Get("Content-Type"))
	var got hubloov1.GetMachineResponse
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
	assert.True(t, proto.Equal(studio, got.GetMachine()))
	assert.Contains(t, rec.Body.String(), `"api_versions"`)
}

func TestMachineAnswersProtobufWhenAsked(t *testing.T) {
	machines := mocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(studio, nil)

	rec := get(t, machines, "/v1/machine", api.ContentTypeProtobuf)

	assert.Equal(t, api.ContentTypeProtobuf, rec.Header().Get("Content-Type"))
	var got hubloov1.GetMachineResponse
	require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got))
	assert.True(t, proto.Equal(studio, got.GetMachine()))
}

func TestMachineAnswersAnErrorEnvelope(t *testing.T) {
	machines := mocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(nil, errors.New("disk"))

	rec := get(t, machines, "/v1/machine", "")

	assert.Equal(t, http.StatusInternalServerError, rec.Code)
	var got hubloov1.Error
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
	assert.Equal(t, "INTERNAL", got.GetCode())
}

func TestAnUnknownRouteAnswersNotFound(t *testing.T) {
	rec := get(t, mocks.NewMachineService(t), "/v1/nothing", "")

	assert.Equal(t, http.StatusNotFound, rec.Code)
	var got hubloov1.Error
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
	assert.Equal(t, "NOT_FOUND", got.GetCode())
}

func TestStreamIsServedByTheStream(t *testing.T) {
	events := streammocks.NewStream(t)
	events.EXPECT().ServeHTTP(mock.Anything, mock.Anything).Run(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusSwitchingProtocols)
	})
	req := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/stream", nil)
	rec := httptest.NewRecorder()

	api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), events, searchmocks.NewSearchIndex(t), defaultUser,
		projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t),
		sessionmocks.NewSessionService(t), modulemocks.NewRunner(t), inspectormocks.NewInspector(t), importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop()).ServeHTTP(rec, req)

	assert.Equal(t, http.StatusSwitchingProtocols, rec.Code)
}

// The routes the API serves are exactly those the services of proto/ declare.
func TestRoutesMatchTheProtoAnnotations(t *testing.T) {
	var declared []api.Route
	protoregistry.GlobalFiles.RangeFilesByPackage("hubloo.v1", func(file protoreflect.FileDescriptor) bool {
		services := file.Services()
		for i := range services.Len() {
			methods := services.Get(i).Methods()
			for j := range methods.Len() {
				rule, ok := proto.GetExtension(methods.Get(j).Options(), annotations.E_Http).(*annotations.HttpRule)
				require.True(t, ok)
				declared = append(declared, route(rule))
			}
		}
		return true
	})
	sortRoutes := func(a, b api.Route) int {
		if a.Path == b.Path {
			return compare(a.Method, b.Method)
		}
		return compare(a.Path, b.Path)
	}
	served := api.Routes()
	slices.SortFunc(declared, sortRoutes)
	slices.SortFunc(served, sortRoutes)

	assert.Equal(t, declared, served)
}

func route(rule *annotations.HttpRule) api.Route {
	switch pattern := rule.GetPattern().(type) {
	case *annotations.HttpRule_Get:
		return api.Route{Method: http.MethodGet, Path: pattern.Get}
	case *annotations.HttpRule_Post:
		return api.Route{Method: http.MethodPost, Path: pattern.Post}
	case *annotations.HttpRule_Put:
		return api.Route{Method: http.MethodPut, Path: pattern.Put}
	case *annotations.HttpRule_Patch:
		return api.Route{Method: http.MethodPatch, Path: pattern.Patch}
	case *annotations.HttpRule_Delete:
		return api.Route{Method: http.MethodDelete, Path: pattern.Delete}
	default:
		return api.Route{}
	}
}

func compare(a, b string) int {
	switch {
	case a < b:
		return -1
	case a > b:
		return 1
	default:
		return 0
	}
}

func TestTheSocketHandlerMarksItsRequestsLocal(t *testing.T) {
	var local bool
	inner := http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) { local = identity.IsLocal(r.Context()) })

	api.NewSocketHandler(inner, pairingmocks.NewPairing(t), adminmocks.NewAdmin(t), zerolog.Nop()).ServeHTTP(httptest.NewRecorder(), httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/machine", nil))

	assert.True(t, local)
}
