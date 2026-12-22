package api_test

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	adminmocks "github.com/hubloo/hubloo/internal/admin/mocks"
	"github.com/hubloo/hubloo/internal/api"
	cardmocks "github.com/hubloo/hubloo/internal/card/mocks"
	"github.com/hubloo/hubloo/internal/directory"
	directorymocks "github.com/hubloo/hubloo/internal/directory/mocks"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	identitymocks "github.com/hubloo/hubloo/internal/identity/mocks"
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

// serveDirectories serves req without the mark of the socket, as for a person of the network.
func serveDirectories(t *testing.T, disk directory.Disk, users identity.Identity, req *http.Request) *httptest.ResponseRecorder {
	t.Helper()
	rec := httptest.NewRecorder()
	directoriesHandler(t, disk, users).ServeHTTP(rec, req)
	return rec
}

func directoriesHandler(t *testing.T, disk directory.Disk, users identity.Identity) http.Handler {
	t.Helper()
	return api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t), users,
		projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), sessionmocks.NewSessionService(t),
		modulemocks.NewRunner(t), inspectormocks.NewInspector(t), importermocks.NewService(t), disk,
		usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
}

func listDirectories(t *testing.T, path string) *http.Request {
	t.Helper()
	target := "/v1/directories"
	if path != "" {
		target += "?path=" + url.QueryEscape(path)
	}
	return httptest.NewRequestWithContext(t.Context(), http.MethodGet, target, nil)
}

var projects = directory.Listing{Path: "/Users/ada/Projects", Directories: []directory.Directory{
	{Name: "hubloo", Path: "/Users/ada/Projects/hubloo"},
	{Name: "my shop", Path: "/Users/ada/Projects/my shop"},
}}

var projectsMessage = &hubloov1.ListDirectoriesResponse{Path: "/Users/ada/Projects", Directories: []*hubloov1.Directory{
	{Name: "hubloo", Path: "/Users/ada/Projects/hubloo"},
	{Name: "my shop", Path: "/Users/ada/Projects/my shop"},
}}

func TestListDirectoriesAnswersTheDirectoriesInsideThePath(t *testing.T) {
	disk := directorymocks.NewDisk(t)
	disk.EXPECT().List(mock.Anything, "/Users/ada/Projects").Return(projects, nil)

	rec := serveDirectories(t, disk, theUser(t), listDirectories(t, "/Users/ada/Projects"))

	require.Equal(t, http.StatusOK, rec.Code)
	got := decodeJSON(t, rec, &hubloov1.ListDirectoriesResponse{})
	assert.True(t, proto.Equal(projectsMessage, got), "%v", got)
}

func TestListDirectoriesAnswersProtobufWhenAsked(t *testing.T) {
	disk := directorymocks.NewDisk(t)
	disk.EXPECT().List(mock.Anything, "/Users/ada/Projects").Return(projects, nil)
	req := listDirectories(t, "/Users/ada/Projects")
	req.Header.Set("Accept", api.ContentTypeProtobuf)

	rec := serveDirectories(t, disk, theUser(t), req)

	require.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.ListDirectoriesResponse
	require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got))
	assert.True(t, proto.Equal(projectsMessage, &got), "%v", &got)
}

func TestListDirectoriesWithoutAPathListsTheHome(t *testing.T) {
	disk := directorymocks.NewDisk(t)
	disk.EXPECT().List(mock.Anything, "").Return(directory.Listing{Path: "/Users/ada"}, nil)

	rec := serveDirectories(t, disk, theUser(t), listDirectories(t, ""))

	require.Equal(t, http.StatusOK, rec.Code)
	got := decodeJSON(t, rec, &hubloov1.ListDirectoriesResponse{})
	assert.Equal(t, "/Users/ada", got.GetPath())
	assert.Empty(t, got.GetDirectories())
	assert.Contains(t, rec.Body.String(), `"directories":[]`, "an empty listing still says so")
}

// The user of the socket browses the disk of the machine as a person of the network does, whose
// requests the handler of the API serves without the mark of the socket.
func TestListDirectoriesServesTheUserOfTheSocket(t *testing.T) {
	disk := directorymocks.NewDisk(t)
	disk.EXPECT().List(mock.Anything, "/Users/ada/Projects").Return(projects, nil)
	rec := httptest.NewRecorder()

	api.NewSocketHandler(directoriesHandler(t, disk, theUser(t)), pairingmocks.NewPairing(t), adminmocks.NewAdmin(t), zerolog.Nop()).ServeHTTP(rec, listDirectories(t, "/Users/ada/Projects"))

	assert.Equal(t, http.StatusOK, rec.Code)
}

func TestListDirectoriesAnswersWhyItCannotList(t *testing.T) {
	cases := map[string]struct {
		err    error
		status int
		code   string
	}{
		"not absolute and clean": {fmt.Errorf(`"a/../b": %w`, directory.ErrInvalidPath), http.StatusBadRequest, "INVALID_PATH"},
		"not a directory":        {fmt.Errorf("list /etc/hosts: %w", directory.ErrNotDirectory), http.StatusBadRequest, "NOT_A_DIRECTORY"},
		"missing":                {fmt.Errorf("list /nowhere: %w", directory.ErrNotFound), http.StatusNotFound, "DIRECTORY_NOT_FOUND"},
		"not readable":           {fmt.Errorf("list /private: %w", directory.ErrPermissionDenied), http.StatusForbidden, "PERMISSION_DENIED"},
		"cancelled":              {fmt.Errorf("list /: %w", context.Canceled), 499, "CANCELLED"},
		"failed":                 {errors.New("input/output error"), http.StatusInternalServerError, "INTERNAL"},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			disk := directorymocks.NewDisk(t)
			disk.EXPECT().List(mock.Anything, "/somewhere").Return(directory.Listing{}, c.err)

			rec := serveDirectories(t, disk, theUser(t), listDirectories(t, "/somewhere"))

			assert.Equal(t, c.status, rec.Code)
			assert.Equal(t, c.code, decodeJSON(t, rec, &hubloov1.Error{}).GetCode())
		})
	}
}

func TestListDirectoriesNeedsAUser(t *testing.T) {
	users := identitymocks.NewIdentity(t)
	users.EXPECT().UserID(mock.Anything).Return("", identity.ErrUnauthenticated)

	rec := serveDirectories(t, directorymocks.NewDisk(t), users, listDirectories(t, "/"))

	assert.Equal(t, http.StatusUnauthorized, rec.Code)
	assert.Equal(t, "UNAUTHENTICATED", decodeJSON(t, rec, &hubloov1.Error{}).GetCode())
}
