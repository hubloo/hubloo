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
	cardmocks "github.com/hubloo/hubloo/internal/card/mocks"
	directorymocks "github.com/hubloo/hubloo/internal/directory/mocks"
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
	runmocks "github.com/hubloo/hubloo/internal/taskrunservice/mocks"
	taskmocks "github.com/hubloo/hubloo/internal/taskservice/mocks"
	toolmocks "github.com/hubloo/hubloo/internal/tool/mocks"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
)

var apiProject = &hubloov1.Project{Id: "prj_1", Name: "api", Remote: "github.com/hubloo/api", Folder: "/work/api"}

// projectsRequest answers a request of users to the API whose projects are projects.
func projectsRequest(t *testing.T, projects *projectmocks.ProjectRepository, users identity.Identity, target, accept string) *httptest.ResponseRecorder {
	t.Helper()
	return foldersRequest(t, projects, projectmocks.NewFolderInspector(t), users, target, accept)
}

// foldersRequest answers a request of users to the API whose projects are projects and whose
// folders folders inspects.
func foldersRequest(
	t *testing.T, projects *projectmocks.ProjectRepository, folders *projectmocks.FolderInspector, users identity.Identity,
	target, accept string,
) *httptest.ResponseRecorder {
	t.Helper()
	handler := api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t), users,
		projects, folders, sessionmocks.NewSessionService(t), modulemocks.NewRunner(t), inspectormocks.NewInspector(t),
		importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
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

	for _, target := range []string{"/v1/projects", "/v1/projects/prj_1", "/v1/folders/inspect?path=/work"} {
		rec := projectsRequest(t, projectmocks.NewProjectRepository(t), nobody, target, "")

		assert.Equal(t, http.StatusUnauthorized, rec.Code)
		assert.Equal(t, "UNAUTHENTICATED", errorCode(t, rec))
	}
}

func TestInspectFolderAnswersWhatTheFolderIs(t *testing.T) {
	folders := projectmocks.NewFolderInspector(t)
	inspected := &hubloov1.InspectFolderResponse{
		Path: "/work/api", Exists: true, IsRepo: true, Remote: "github.com/hubloo/api", Place: "apps/mac",
	}
	folders.EXPECT().Inspect(mock.Anything, "/work/api/apps/mac", false).Return(inspected, nil)

	rec := foldersRequest(t, projectmocks.NewProjectRepository(t), folders, defaultUser,
		"/v1/folders/inspect?path=%2Fwork%2Fapi%2Fapps%2Fmac", api.ContentTypeProtobuf)

	assert.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.InspectFolderResponse
	require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got))
	assert.True(t, proto.Equal(inspected, &got))
}

func TestInspectFolderAnswersTheWorksitesWhenAsked(t *testing.T) {
	folders := projectmocks.NewFolderInspector(t)
	inspected := &hubloov1.InspectFolderResponse{
		Path: "/work/api", Exists: true, IsRepo: true, Branch: "feat/login",
		Worksites: []*hubloov1.WorksiteOffer{{Provider: "colony", Title: "Colony", Base: "main"}},
	}
	folders.EXPECT().Inspect(mock.Anything, "/work/api", true).Return(inspected, nil)

	rec := foldersRequest(t, projectmocks.NewProjectRepository(t), folders, defaultUser,
		"/v1/folders/inspect?path=%2Fwork%2Fapi&worksites=true", api.ContentTypeProtobuf)

	assert.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.InspectFolderResponse
	require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got))
	assert.True(t, proto.Equal(inspected, &got))
}

func TestInspectFolderRefusesARelativePath(t *testing.T) {
	folders := projectmocks.NewFolderInspector(t)
	folders.EXPECT().Inspect(mock.Anything, "work", false).Return(nil, project.ErrRelativeFolder)

	rec := foldersRequest(t, projectmocks.NewProjectRepository(t), folders, defaultUser, "/v1/folders/inspect?path=work", "")

	assert.Equal(t, http.StatusBadRequest, rec.Code)
	assert.Equal(t, "INVALID_ARGUMENT", errorCode(t, rec))
}

func TestInspectFolderAnswersAnErrorEnvelope(t *testing.T) {
	folders := projectmocks.NewFolderInspector(t)
	folders.EXPECT().Inspect(mock.Anything, "/work", false).Return(nil, errors.New("git"))

	rec := foldersRequest(t, projectmocks.NewProjectRepository(t), folders, defaultUser, "/v1/folders/inspect?path=/work", "")

	assert.Equal(t, http.StatusInternalServerError, rec.Code)
	assert.Equal(t, "INTERNAL", errorCode(t, rec))
}
