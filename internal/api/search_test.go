package api_test

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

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
	projectmocks "github.com/hubloo/hubloo/internal/project/mocks"
	"github.com/hubloo/hubloo/internal/search"
	searchmocks "github.com/hubloo/hubloo/internal/search/mocks"
	sessionmocks "github.com/hubloo/hubloo/internal/sessionservice/mocks"
	streammocks "github.com/hubloo/hubloo/internal/stream/mocks"
	runmocks "github.com/hubloo/hubloo/internal/taskrunservice/mocks"
	taskmocks "github.com/hubloo/hubloo/internal/taskservice/mocks"
	toolmocks "github.com/hubloo/hubloo/internal/tool/mocks"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
)

const owner = "usr_01"

var defaultUser = local.New(identity.FixedUser(owner))

func searchRequest(t *testing.T, index *searchmocks.SearchIndex, users identity.Identity, target, accept string) *httptest.ResponseRecorder {
	t.Helper()
	return searchRequestLogged(t, index, users, target, accept, zerolog.Nop())
}

func searchRequestLogged(t *testing.T, index *searchmocks.SearchIndex, users identity.Identity, target, accept string, log zerolog.Logger) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequestWithContext(t.Context(), http.MethodGet, target, nil)
	if accept != "" {
		req.Header.Set("Accept", accept)
	}
	rec := httptest.NewRecorder()
	api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), index, users,
		projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t),
		sessionmocks.NewSessionService(t), modulemocks.NewRunner(t), inspectormocks.NewInspector(t), importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), log).ServeHTTP(rec, req)
	return rec
}

func errorCode(t *testing.T, rec *httptest.ResponseRecorder) string {
	t.Helper()
	var got hubloov1.Error
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
	return got.GetCode()
}

var hits = []*hubloov1.SearchHit{
	{
		Target: &hubloov1.SearchHit_Session{Session: &hubloov1.SessionHit{SessionId: "ses_1", Title: "Fix the login"}},
		Score:  2.5, Time: timestamppb.Now(),
	},
	{
		Target: &hubloov1.SearchHit_Item{Item: &hubloov1.ItemHit{
			SessionId: "ses_1", SessionTitle: "Fix the login", ItemId: "itm_1",
			Snippet: []*hubloov1.SnippetSpan{{Text: "the "}, {Text: "login", Match: true}, {Text: " fails"}},
		}},
		Score: 1.5, Time: timestamppb.Now(),
	},
}

func TestSearchAnswersTheHitsOfTheUser(t *testing.T) {
	index := searchmocks.NewSearchIndex(t)
	index.EXPECT().Search(mock.Anything, owner, "fix the lo", 10).Return(hits, nil)

	rec := searchRequest(t, index, defaultUser, "/v1/search?query=fix+the+lo&limit=10", "")

	assert.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.SearchResponse
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
	assert.True(t, proto.Equal(&hubloov1.SearchResponse{Hits: hits}, &got))
	assert.Contains(t, rec.Body.String(), `"session_title"`)
}

func TestSearchAnswersProtobufWhenAsked(t *testing.T) {
	index := searchmocks.NewSearchIndex(t)
	index.EXPECT().Search(mock.Anything, owner, "", 0).Return([]*hubloov1.SearchHit{}, nil)

	rec := searchRequest(t, index, defaultUser, "/v1/search", api.ContentTypeProtobuf)

	assert.Equal(t, http.StatusOK, rec.Code)
	assert.Equal(t, api.ContentTypeProtobuf, rec.Header().Get("Content-Type"))
	var got hubloov1.SearchResponse
	require.NoError(t, proto.Unmarshal(rec.Body.Bytes(), &got))
	assert.Empty(t, got.GetHits())
}

func TestSearchRefusesBadParameters(t *testing.T) {
	for _, target := range []string{
		"/v1/search?query=x&limit=ten",
		"/v1/search?query=x&limit=99999999999",
		"/v1/search?query=x&limit=-1",
	} {
		rec := searchRequest(t, searchmocks.NewSearchIndex(t), defaultUser, target, "")

		assert.Equal(t, http.StatusBadRequest, rec.Code, target)
		assert.Equal(t, "INVALID_ARGUMENT", errorCode(t, rec), target)
	}
}

func TestSearchRefusesAQueryTooLong(t *testing.T) {
	index := searchmocks.NewSearchIndex(t)
	index.EXPECT().Search(mock.Anything, owner, "long", 0).Return(nil, search.ErrQueryTooLong)

	rec := searchRequest(t, index, defaultUser, "/v1/search?query=long", "")

	assert.Equal(t, http.StatusBadRequest, rec.Code)
	assert.Equal(t, "SEARCH_QUERY_TOO_LONG", errorCode(t, rec))
}

func TestSearchAnswersAFailureOfTheIndex(t *testing.T) {
	index := searchmocks.NewSearchIndex(t)
	index.EXPECT().Search(mock.Anything, owner, "x", 0).Return(nil, errors.New("disk"))

	rec := searchRequest(t, index, defaultUser, "/v1/search?query=x", "")

	assert.Equal(t, http.StatusInternalServerError, rec.Code)
	assert.Equal(t, "INTERNAL", errorCode(t, rec))
}

func TestSearchAnswersTheEndOfTheRequestWithoutLoggingAnError(t *testing.T) {
	for _, tc := range []struct {
		err    error
		status int
		code   string
	}{
		{err: context.Canceled, status: 499, code: "CANCELLED"},
		{err: fmt.Errorf("search: %w", context.DeadlineExceeded), status: http.StatusGatewayTimeout, code: "DEADLINE_EXCEEDED"},
	} {
		index := searchmocks.NewSearchIndex(t)
		index.EXPECT().Search(mock.Anything, owner, "x", 0).Return(nil, tc.err)
		var logs bytes.Buffer

		rec := searchRequestLogged(t, index, defaultUser, "/v1/search?query=x", "", zerolog.New(&logs).Level(zerolog.InfoLevel))

		assert.Equal(t, tc.status, rec.Code)
		assert.Equal(t, tc.code, errorCode(t, rec))
		assert.Empty(t, logs.String())
	}
}

func TestSearchLogsAFailureOfTheIndex(t *testing.T) {
	index := searchmocks.NewSearchIndex(t)
	index.EXPECT().Search(mock.Anything, owner, "x", 0).Return(nil, errors.New("disk"))
	var logs bytes.Buffer

	searchRequestLogged(t, index, defaultUser, "/v1/search?query=x", "", zerolog.New(&logs).Level(zerolog.InfoLevel))

	assert.Contains(t, logs.String(), `"level":"error"`)
}
