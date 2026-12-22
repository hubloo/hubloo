package api_test

import (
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
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	adminmocks "github.com/hubloo/hubloo/internal/admin/mocks"
	"github.com/hubloo/hubloo/internal/api"
	cardmocks "github.com/hubloo/hubloo/internal/card/mocks"
	directorymocks "github.com/hubloo/hubloo/internal/directory/mocks"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/identity"
	identitymocks "github.com/hubloo/hubloo/internal/identity/mocks"
	"github.com/hubloo/hubloo/internal/importer"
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

// serveHistory serves req on the socket, as the user of the machine.
func serveHistory(t *testing.T, imports *importermocks.Service, users identity.Identity, req *http.Request) *httptest.ResponseRecorder {
	t.Helper()
	rec := httptest.NewRecorder()
	api.NewSocketHandler(historyHandler(t, imports, users), pairingmocks.NewPairing(t), adminmocks.NewAdmin(t), zerolog.Nop()).ServeHTTP(rec, req)
	return rec
}

// historyHandler is the handler of the API, which marks no request local by itself.
func historyHandler(t *testing.T, imports *importermocks.Service, users identity.Identity) http.Handler {
	t.Helper()
	return api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t), users,
		projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), sessionmocks.NewSessionService(t), modulemocks.NewRunner(t), inspectormocks.NewInspector(t), imports,
		directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
}

func request(t *testing.T, method, path, contentType string, body []byte) *http.Request {
	t.Helper()
	req := httptest.NewRequestWithContext(t.Context(), method, path, strings.NewReader(string(body)))
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	return req
}

func theUser(t *testing.T) identity.Identity {
	t.Helper()
	users := identitymocks.NewIdentity(t)
	users.EXPECT().UserID(mock.Anything).Return("usr_1", nil)
	return users
}

func decodeJSON[M proto.Message](t *testing.T, rec *httptest.ResponseRecorder, msg M) M {
	t.Helper()
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), msg), rec.Body.String())
	return msg
}

func TestGetImportSettingsAnswersTheSettingsOfTheUser(t *testing.T) {
	imports := importermocks.NewService(t)
	at := time.Date(2026, 11, 30, 9, 0, 0, 0, time.UTC)
	imports.EXPECT().Settings(mock.Anything, "usr_1").
		Return(importer.Settings{ImportExisting: true, AutoImport: true, ExistingImportedAt: at}, nil)

	rec := serveHistory(t, imports, theUser(t), request(t, http.MethodGet, "/v1/history/settings", "", nil))

	require.Equal(t, http.StatusOK, rec.Code)
	got := decodeJSON(t, rec, &hubloov1.GetImportSettingsResponse{}).GetSettings()
	assert.True(t, got.GetImportExisting())
	assert.True(t, got.GetAutoImport())
	assert.Equal(t, at, got.GetExistingImportTime().AsTime())
}

func TestGetImportSettingsLeavesOutAnImportNeverFinished(t *testing.T) {
	imports := importermocks.NewService(t)
	imports.EXPECT().Settings(mock.Anything, "usr_1").Return(importer.DefaultSettings, nil)

	rec := serveHistory(t, imports, theUser(t), request(t, http.MethodGet, "/v1/history/settings", "", nil))

	got := decodeJSON(t, rec, &hubloov1.GetImportSettingsResponse{}).GetSettings()
	assert.Nil(t, got.GetExistingImportTime())
	assert.True(t, got.GetAutoImport())
}

func TestUpdateImportSettingsChangesWhatIsSet(t *testing.T) {
	for name, contentType := range map[string]string{"json": "application/json", "protobuf": api.ContentTypeProtobuf} {
		t.Run(name, func(t *testing.T) {
			imports := importermocks.NewService(t)
			imports.EXPECT().UpdateSettings(mock.Anything, "usr_1", mock.MatchedBy(func(c importer.SettingsChange) bool {
				return c.ImportExisting != nil && *c.ImportExisting && c.AutoImport == nil
			})).Return(importer.Settings{ImportExisting: true, AutoImport: true}, nil)
			existing := true
			req := &hubloov1.UpdateImportSettingsRequest{ImportExisting: &existing}
			var body []byte
			var err error
			if contentType == api.ContentTypeProtobuf {
				body, err = proto.Marshal(req)
			} else {
				body, err = protojson.Marshal(req)
			}
			require.NoError(t, err)

			rec := serveHistory(t, imports, theUser(t), request(t, http.MethodPatch, "/v1/history/settings", contentType, body))

			require.Equal(t, http.StatusOK, rec.Code)
			got := decodeJSON(t, rec, &hubloov1.UpdateImportSettingsResponse{}).GetSettings()
			assert.True(t, got.GetImportExisting())
		})
	}
}

func TestUpdateImportSettingsWithAnEmptyBodyChangesNothing(t *testing.T) {
	imports := importermocks.NewService(t)
	imports.EXPECT().UpdateSettings(mock.Anything, "usr_1", importer.SettingsChange{}).Return(importer.DefaultSettings, nil)

	rec := serveHistory(t, imports, theUser(t), request(t, http.MethodPatch, "/v1/history/settings", "", nil))

	assert.Equal(t, http.StatusOK, rec.Code)
}

func TestUpdateImportSettingsRefusesAMalformedBody(t *testing.T) {
	rec := serveHistory(t, importermocks.NewService(t), theUser(t),
		request(t, http.MethodPatch, "/v1/history/settings", "application/json", []byte(`{"auto_import":"maybe"}`)))

	assert.Equal(t, http.StatusBadRequest, rec.Code)
	assert.Equal(t, "INVALID_ARGUMENT", decodeJSON(t, rec, &hubloov1.Error{}).GetCode())
}

func TestUpdateImportSettingsRefusesAFieldItDoesNotKnow(t *testing.T) {
	for _, body := range []string{`{"settings":{"auto_import":true}}`, `{"auto_import":true,"autoImport2":false}`} {
		rec := serveHistory(t, importermocks.NewService(t), theUser(t),
			request(t, http.MethodPatch, "/v1/history/settings", "application/json", []byte(body)))

		assert.Equal(t, http.StatusBadRequest, rec.Code, body)
		assert.Equal(t, "INVALID_ARGUMENT", decodeJSON(t, rec, &hubloov1.Error{}).GetCode(), body)
	}
}

func TestTheFailuresOfTheSettingsAnswerInternal(t *testing.T) {
	imports := importermocks.NewService(t)
	imports.EXPECT().Settings(mock.Anything, "usr_1").Return(importer.Settings{}, errors.New("disk"))
	imports.EXPECT().UpdateSettings(mock.Anything, "usr_1", mock.Anything).Return(importer.Settings{}, errors.New("disk"))

	for _, req := range []*http.Request{
		request(t, http.MethodGet, "/v1/history/settings", "", nil),
		request(t, http.MethodPatch, "/v1/history/settings", "application/json", []byte(`{}`)),
	} {
		rec := serveHistory(t, imports, theUser(t), req)

		assert.Equal(t, http.StatusInternalServerError, rec.Code)
		assert.Equal(t, "INTERNAL", decodeJSON(t, rec, &hubloov1.Error{}).GetCode())
	}
}

func TestGetImportProgressAnswersTheJob(t *testing.T) {
	cases := map[string]struct {
		err  error
		code string
	}{
		"went through": {nil, ""},
		"cancelled":    {fmt.Errorf("import: %w", context.Canceled), "CANCELLED"},
		"closed":       {history.ErrImporterClosed, "IMPORTER_CLOSED"},
		"unreadable":   {errors.New("list the conversations: denied"), "HISTORY_UNREADABLE"},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			imports := importermocks.NewService(t)
			imports.EXPECT().Progress("usr_1").Return(importer.JobStatus{
				Progress: history.Progress{Total: 5, Done: 4, Imported: 2, Failed: 1, Skipped: 1}, Err: c.err,
			}, true)

			rec := serveHistory(t, imports, theUser(t), request(t, http.MethodGet, "/v1/history/progress", "", nil))

			require.Equal(t, http.StatusOK, rec.Code)
			got := decodeJSON(t, rec, &hubloov1.GetImportProgressResponse{}).GetProgress()
			assert.True(t, proto.Equal(&hubloov1.ImportProgress{Total: 5, Done: 4, Imported: 2, Failed: 1, Skipped: 1, Error: c.code}, got), "%v", got)
		})
	}
}

func TestGetImportProgressAnswersNothingWhenNoJobRan(t *testing.T) {
	imports := importermocks.NewService(t)
	imports.EXPECT().Progress("usr_1").Return(importer.JobStatus{}, false)

	rec := serveHistory(t, imports, theUser(t), request(t, http.MethodGet, "/v1/history/progress", "", nil))

	require.Equal(t, http.StatusOK, rec.Code)
	assert.Nil(t, decodeJSON(t, rec, &hubloov1.GetImportProgressResponse{}).GetProgress())
}

func TestTheHistoryRoutesNeedAUser(t *testing.T) {
	cases := map[string]struct {
		err    error
		status int
		code   string
	}{
		"unknown":    {identity.ErrUnauthenticated, http.StatusUnauthorized, "UNAUTHENTICATED"},
		"unreadable": {errors.New("disk"), http.StatusInternalServerError, "INTERNAL"},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			for _, req := range []*http.Request{
				request(t, http.MethodGet, "/v1/history/settings", "", nil),
				request(t, http.MethodPatch, "/v1/history/settings", "", nil),
				request(t, http.MethodGet, "/v1/history/progress", "", nil),
			} {
				users := identitymocks.NewIdentity(t)
				users.EXPECT().UserID(mock.Anything).Return("", c.err)

				rec := serveHistory(t, importermocks.NewService(t), users, req)

				assert.Equal(t, c.status, rec.Code)
				assert.Equal(t, c.code, decodeJSON(t, rec, &hubloov1.Error{}).GetCode())
			}
		})
	}
}

// A request the handler of the socket did not mark local, as one of the network listener, never
// reaches the history of the terminal, which is the user's of the socket: the service is not even
// asked.
func TestTheHistoryRoutesRefuseARequestNotMarkedLocal(t *testing.T) {
	for _, req := range []*http.Request{
		request(t, http.MethodGet, "/v1/history/settings", "", nil),
		request(t, http.MethodPatch, "/v1/history/settings", "application/json", []byte(`{"import_existing":true}`)),
		request(t, http.MethodGet, "/v1/history/progress", "", nil),
	} {
		rec := httptest.NewRecorder()

		historyHandler(t, importermocks.NewService(t), theUser(t)).ServeHTTP(rec, req)

		assert.Equal(t, http.StatusForbidden, rec.Code, req.Method+" "+req.URL.Path)
		assert.Equal(t, "PERMISSION_DENIED", decodeJSON(t, rec, &hubloov1.Error{}).GetCode())
	}
}

func TestTheHistorySettingsRefuseAUserTheHistoryIsNotImportedFor(t *testing.T) {
	imports := importermocks.NewService(t)
	imports.EXPECT().Settings(mock.Anything, "usr_1").Return(importer.Settings{}, fmt.Errorf("read: %w", importer.ErrNotOwner))
	imports.EXPECT().UpdateSettings(mock.Anything, "usr_1", mock.Anything).Return(importer.Settings{}, importer.ErrNotOwner)

	for _, req := range []*http.Request{
		request(t, http.MethodGet, "/v1/history/settings", "", nil),
		request(t, http.MethodPatch, "/v1/history/settings", "application/json", []byte(`{}`)),
	} {
		rec := serveHistory(t, imports, theUser(t), req)

		assert.Equal(t, http.StatusForbidden, rec.Code)
		assert.Equal(t, "HISTORY_NOT_OWNED", decodeJSON(t, rec, &hubloov1.Error{}).GetCode())
	}
}
