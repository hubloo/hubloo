package api_test

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/api"
	cardmocks "github.com/hubloo/hubloo/internal/card/mocks"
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
	runmocks "github.com/hubloo/hubloo/internal/taskrunservice/mocks"
	taskmocks "github.com/hubloo/hubloo/internal/taskservice/mocks"
	"github.com/hubloo/hubloo/internal/tool"
	toolmocks "github.com/hubloo/hubloo/internal/tool/mocks"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
)

func serveTools(t *testing.T, tools tool.Tools, users identity.Identity, accept string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/machine/tools", nil)
	if accept != "" {
		req.Header.Set("Accept", accept)
	}
	return serveToolRequest(t, tools, users, req)
}

func serveToolRequest(t *testing.T, tools tool.Tools, users identity.Identity, req *http.Request) *httptest.ResponseRecorder {
	t.Helper()
	handler := api.NewHandler(mocks.NewMachineService(t), tools, streammocks.NewStream(t), searchmocks.NewSearchIndex(t),
		users, projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t),
		sessionmocks.NewSessionService(t), modulemocks.NewRunner(t), inspectormocks.NewInspector(t),
		importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	return rec
}

// join posts body to the join of the tool named name.
func join(t *testing.T, tools tool.Tools, users identity.Identity, name, contentType string, body []byte) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/machine/tools/"+name+"/join", bytes.NewReader(body))
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	return serveToolRequest(t, tools, users, req)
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

func TestListToolsGivesTheAccountOfAToolPerUserToItsUser(t *testing.T) {
	tools := toolmocks.NewTools(t)
	tools.EXPECT().Statuses(mock.Anything).RunAndReturn(func(ctx context.Context) []tool.Status {
		userID, err := identity.UserFrom(ctx)
		require.NoError(t, err)
		assert.Equal(t, "usr_1", userID, "a tool per user answers for the user of the request")
		return []tool.Status{{
			Name: "remember", Title: "Remember", Installed: true, Version: "v0.2.0", Path: "/Users/ada/go/bin/remember",
			Account: &tool.Account{Server: "https://100.96.140.41:7444", Name: "ada"},
		}}
	})

	rec := serveTools(t, tools, theUser(t), "")

	require.Equal(t, http.StatusOK, rec.Code)
	got := decodeJSON(t, rec, &hubloov1.ListToolsResponse{}).GetTools()
	require.Len(t, got, 1)
	assert.Equal(t, "https://100.96.140.41:7444", got[0].GetAccount().GetServer())
	assert.Equal(t, "ada", got[0].GetAccount().GetName())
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

func TestJoinToolJoinsTheUserOfTheRequestWithTheSealedCode(t *testing.T) {
	tools := toolmocks.NewTools(t)
	tools.EXPECT().Join(mock.Anything, tool.JoinRequest{Name: "remember", UserID: "usr_1", SealedCode: []byte("sealed")}).
		Return(tool.Status{
			Name: "remember", Title: "Remember", Installed: true, Version: "v0.2.0", Path: "/opt/remember", Reason: "never shown",
			Account: &tool.Account{Server: "https://host:7444", Name: "ada"},
		}, nil)
	body, err := proto.Marshal(&hubloov1.JoinToolRequest{SealedCode: []byte("sealed")})
	require.NoError(t, err)

	rec := join(t, tools, theUser(t), "remember", api.ContentTypeProtobuf, body)

	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	got := decodeJSON(t, rec, &hubloov1.JoinToolResponse{}).GetTool()
	want := &hubloov1.Tool{
		Name: "remember", Title: "Remember", Version: "v0.2.0",
		Account: &hubloov1.ToolAccount{Server: "https://host:7444", Name: "ada"},
	}
	assert.True(t, proto.Equal(want, got), "%v", got)
}

func TestJoinToolTakesJSONAndIgnoresTheFieldsOfANewerApp(t *testing.T) {
	tools := toolmocks.NewTools(t)
	tools.EXPECT().Join(mock.Anything, tool.JoinRequest{Name: "remember", UserID: "usr_1", Code: "remember1:abc"}).
		Return(tool.Status{Name: "remember", Installed: true}, nil)

	rec := join(t, tools, theUser(t), "remember", "", []byte(`{"name":"remember","code":"remember1:abc","later":1}`))

	assert.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
}

func TestJoinToolRefusesABodyForAnotherToolOrUnreadable(t *testing.T) {
	for name, body := range map[string]string{
		"another tool": `{"name":"colony","code":"remember1:abc"}`,
		"not JSON":     `{"code":`,
		"too large":    `{"code":"` + strings.Repeat("a", 70<<10) + `"}`,
	} {
		rec := join(t, toolmocks.NewTools(t), theUser(t), "remember", "", []byte(body))

		assert.Equal(t, http.StatusBadRequest, rec.Code, name)
		assert.Equal(t, "INVALID_ARGUMENT", decodeJSON(t, rec, &hubloov1.Error{}).GetCode(), name)
	}
}

func TestJoinToolAnswersEachFailureWithItsStatusAndNeverTheCode(t *testing.T) {
	for _, tc := range []struct {
		err    error
		status int
		code   string
	}{
		{tool.ErrNotFound, http.StatusNotFound, "TOOL_NOT_FOUND"},
		{fmt.Errorf("%w: a code in clear", tool.ErrInvalidArgument), http.StatusBadRequest, "INVALID_ARGUMENT"},
		{&tool.RefusedError{Code: "PAIRING_REFUSED"}, http.StatusBadRequest, "PAIRING_REFUSED"},
		{fmt.Errorf("join remember: %w", tool.ErrNotInstalled), http.StatusConflict, "TOOL_NOT_INSTALLED"},
		{fmt.Errorf("join remember: %w", tool.ErrUnreachable), http.StatusServiceUnavailable, "TOOL_UNREACHABLE"},
		{fmt.Errorf("join remember: %w", tool.ErrOutdated), http.StatusConflict, "TOOL_OUTDATED"},
		{fmt.Errorf("join remember: %w", tool.ErrIncompatible), http.StatusConflict, "TOOL_INCOMPATIBLE"},
		{&tool.MachineError{Code: "INVALID_HOME"}, http.StatusConflict, "INVALID_HOME"},
		{errors.New("remember exited with code 1"), http.StatusInternalServerError, "INTERNAL"},
	} {
		tools := toolmocks.NewTools(t)
		tools.EXPECT().Join(mock.Anything, mock.Anything).Return(tool.Status{}, tc.err)

		rec := join(t, tools, theUser(t), "remember", "", []byte(`{"code":"remember1:secret"}`))

		assert.Equal(t, tc.status, rec.Code, tc.code)
		assert.Equal(t, tc.code, decodeJSON(t, rec, &hubloov1.Error{}).GetCode())
		assert.NotContains(t, rec.Body.String(), "secret", "an answer never quotes the code")
	}
}

func TestJoinToolJoinsTheToolOfThePath(t *testing.T) {
	tools := toolmocks.NewTools(t)
	tools.EXPECT().Join(mock.Anything, tool.JoinRequest{Name: "colony", UserID: "usr_1", SealedCode: []byte("sealed")}).
		Return(tool.Status{}, tool.ErrNotFound)
	body, err := proto.Marshal(&hubloov1.JoinToolRequest{SealedCode: []byte("sealed")})
	require.NoError(t, err)

	rec := join(t, tools, theUser(t), "colony", api.ContentTypeProtobuf, body)

	assert.Equal(t, http.StatusNotFound, rec.Code)
}

func TestJoinToolNeedsAUser(t *testing.T) {
	users := identitymocks.NewIdentity(t)
	users.EXPECT().UserID(mock.Anything).Return("", identity.ErrUnauthenticated)

	rec := join(t, toolmocks.NewTools(t), users, "remember", "", []byte(`{"code":"remember1:abc"}`))

	assert.Equal(t, http.StatusUnauthorized, rec.Code)
}
