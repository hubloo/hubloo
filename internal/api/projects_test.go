package api_test

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/api"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/identity/local"
	importermocks "github.com/hubloo/hubloo/internal/importer/mocks"
	inspectormocks "github.com/hubloo/hubloo/internal/inspector/mocks"
	"github.com/hubloo/hubloo/internal/machine/mocks"
	modulemocks "github.com/hubloo/hubloo/internal/module/mocks"
	"github.com/hubloo/hubloo/internal/project"
	projectmocks "github.com/hubloo/hubloo/internal/project/mocks"
	searchmocks "github.com/hubloo/hubloo/internal/search/mocks"
	sessionmocks "github.com/hubloo/hubloo/internal/sessionservice/mocks"
	streammocks "github.com/hubloo/hubloo/internal/stream/mocks"
)

var apiProject = &hubloov1.Project{Id: "prj_1", Name: "api", Remote: "github.com/hubloo/api", Folder: "/work/api"}

// projectsRequest answers a request of users to the API whose projects are projects.
func projectsRequest(t *testing.T, projects *projectmocks.ProjectRepository, users identity.Identity, target, accept string) *httptest.ResponseRecorder {
	t.Helper()
	handler := api.NewHandler(mocks.NewMachineService(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t), users,
		projects, sessionmocks.NewSessionService(t), modulemocks.NewRunner(t), inspectormocks.NewInspector(t), importermocks.NewService(t), zerolog.Nop())
	return serve(t, handler, target, accept)
}

func TestListProjectsAnswersTheProjectsOfTheUser(t *testing.T) {
	projects := projectmocks.NewProjectRepository(t)
	projects.EXPECT().List(mock.Anything, owner).Return([]*hubloov1.Project{apiProject}, nil)

	rec := projectsRequest(t, projects, defaultUser, "/v1/projects", api.ContentTypeProtobuf)

	assert.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.ListProjectsResponse
	require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got))
	require.Len(t, got.GetProjects(), 1)
	assert.True(t, proto.Equal(apiProject, got.GetProjects()[0]))
}

func TestListProjectsAnswersAnErrorEnvelope(t *testing.T) {
	projects := projectmocks.NewProjectRepository(t)
	projects.EXPECT().List(mock.Anything, owner).Return(nil, errors.New("disk"))

	rec := projectsRequest(t, projects, defaultUser, "/v1/projects", "")

	assert.Equal(t, http.StatusInternalServerError, rec.Code)
	assert.Equal(t, "INTERNAL", errorCode(t, rec))
}

func TestGetProjectAnswersTheProject(t *testing.T) {
	projects := projectmocks.NewProjectRepository(t)
	projects.EXPECT().Get(mock.Anything, owner, "prj_1").Return(apiProject, nil)

	rec := projectsRequest(t, projects, defaultUser, "/v1/projects/prj_1", "")

	assert.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.GetProjectResponse
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
	assert.True(t, proto.Equal(apiProject, got.GetProject()))
}

func TestGetProjectAnswersNotFound(t *testing.T) {
	projects := projectmocks.NewProjectRepository(t)
	projects.EXPECT().Get(mock.Anything, owner, "prj_2").Return(nil, project.ErrNotFound)

	rec := projectsRequest(t, projects, defaultUser, "/v1/projects/prj_2", "")

	assert.Equal(t, http.StatusNotFound, rec.Code)
	assert.Equal(t, "PROJECT_NOT_FOUND", errorCode(t, rec))
}

func TestGetProjectAnswersAnErrorEnvelope(t *testing.T) {
	projects := projectmocks.NewProjectRepository(t)
	projects.EXPECT().Get(mock.Anything, owner, "prj_1").Return(nil, errors.New("disk"))

	rec := projectsRequest(t, projects, defaultUser, "/v1/projects/prj_1", "")

	assert.Equal(t, http.StatusInternalServerError, rec.Code)
	assert.Equal(t, "INTERNAL", errorCode(t, rec))
}

func TestTheProjectsNeedAUser(t *testing.T) {
	nobody := local.New(identity.FixedUser(""))

	for _, target := range []string{"/v1/projects", "/v1/projects/prj_1"} {
		rec := projectsRequest(t, projectmocks.NewProjectRepository(t), nobody, target, "")

		assert.Equal(t, http.StatusUnauthorized, rec.Code)
		assert.Equal(t, "UNAUTHENTICATED", errorCode(t, rec))
	}
}
