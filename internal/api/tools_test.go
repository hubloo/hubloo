package api_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/api"
	directorymocks "github.com/hubloo/hubloo/internal/directory/mocks"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	identitymocks "github.com/hubloo/hubloo/internal/identity/mocks"
	importermocks "github.com/hubloo/hubloo/internal/importer/mocks"
	inspectormocks "github.com/hubloo/hubloo/internal/inspector/mocks"
	"github.com/hubloo/hubloo/internal/machine/mocks"
	modulemocks "github.com/hubloo/hubloo/internal/module/mocks"
	projectmocks "github.com/hubloo/hubloo/internal/project/mocks"
	searchmocks "github.com/hubloo/hubloo/internal/search/mocks"
	sessionmocks "github.com/hubloo/hubloo/internal/sessionservice/mocks"
	streammocks "github.com/hubloo/hubloo/internal/stream/mocks"
	"github.com/hubloo/hubloo/internal/tool"
	toolmocks "github.com/hubloo/hubloo/internal/tool/mocks"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
)

func serveTools(t *testing.T, tools tool.Tools, users identity.Identity, accept string) *httptest.ResponseRecorder {
	t.Helper()
	handler := api.NewHandler(mocks.NewMachineService(t), tools, streammocks.NewStream(t), searchmocks.NewSearchIndex(t),
		users, projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t),
		sessionmocks.NewSessionService(t), modulemocks.NewRunner(t), inspectormocks.NewInspector(t),
		importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), zerolog.Nop())
	req := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/machine/tools", nil)
	if accept != "" {
		req.Header.Set("Accept", accept)
	}
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	return rec
}

func TestListToolsGivesTheInstalledTools(t *testing.T) {
	tools := toolmocks.NewTools(t)
	tools.EXPECT().Statuses(mock.Anything).Return([]tool.Status{
		{Name: "colony", Title: "Colony", Installed: true, Version: "v0.1.0", Path: "/Users/ada/go/bin/colony"},
		{Name: "absent", Title: "Absent", Reason: "absent is not in the PATH"},
		{
			Name: "old", Title: "Old", Installed: true, Version: "v0.0.1", Path: "/opt/old",
			Problem: tool.ProblemOutdated, Reason: "old gives no environments yet: update it",
		},
	})

	rec := serveTools(t, tools, theUser(t), api.ContentTypeProtobuf)

	require.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.ListToolsResponse
	require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got))
	want := &hubloov1.ListToolsResponse{Tools: []*hubloov1.Tool{
		{Name: "colony", Title: "Colony", Version: "v0.1.0"},
		{Name: "old", Title: "Old", Version: "v0.0.1", Problem: tool.ProblemOutdated},
	}}
	assert.True(t, proto.Equal(want, &got), "%v", &got)
}

func TestListToolsWithoutAToolSaysSo(t *testing.T) {
	tools := toolmocks.NewTools(t)
	tools.EXPECT().Statuses(mock.Anything).Return([]tool.Status{{Name: "colony", Title: "Colony"}})

	rec := serveTools(t, tools, theUser(t), "")

	require.Equal(t, http.StatusOK, rec.Code)
	assert.Empty(t, decodeJSON(t, rec, &hubloov1.ListToolsResponse{}).GetTools())
	assert.Contains(t, rec.Body.String(), `"tools":[]`, "an empty list still says so")
	assert.NotContains(t, rec.Body.String(), "PATH", "never the reason")
}

func TestListToolsBoundsTheLook(t *testing.T) {
	tools := toolmocks.NewTools(t)
	tools.EXPECT().Statuses(mock.Anything).RunAndReturn(func(ctx context.Context) []tool.Status {
		deadline, ok := ctx.Deadline()
		assert.True(t, ok, "a look may start the service of a tool: it is bounded")
		assert.WithinDuration(t, time.Now().Add(api.ToolsTimeout), deadline, time.Second)
		return nil
	})

	rec := serveTools(t, tools, theUser(t), "")

	assert.Equal(t, http.StatusOK, rec.Code)
}

func TestListToolsNeedsAUser(t *testing.T) {
	users := identitymocks.NewIdentity(t)
	users.EXPECT().UserID(mock.Anything).Return("", identity.ErrUnauthenticated)

	rec := serveTools(t, toolmocks.NewTools(t), users, "")

	assert.Equal(t, http.StatusUnauthorized, rec.Code)
	assert.Equal(t, "UNAUTHENTICATED", decodeJSON(t, rec, &hubloov1.Error{}).GetCode())
}
