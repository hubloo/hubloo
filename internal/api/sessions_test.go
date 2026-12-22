package api_test

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/api"
	"github.com/hubloo/hubloo/internal/attachment"
	"github.com/hubloo/hubloo/internal/card"
	cardmocks "github.com/hubloo/hubloo/internal/card/mocks"
	directorymocks "github.com/hubloo/hubloo/internal/directory/mocks"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	identitymocks "github.com/hubloo/hubloo/internal/identity/mocks"
	importermocks "github.com/hubloo/hubloo/internal/importer/mocks"
	inspectormocks "github.com/hubloo/hubloo/internal/inspector/mocks"
	"github.com/hubloo/hubloo/internal/machine/mocks"
	"github.com/hubloo/hubloo/internal/module"
	modulemocks "github.com/hubloo/hubloo/internal/module/mocks"
	projectmocks "github.com/hubloo/hubloo/internal/project/mocks"
	searchmocks "github.com/hubloo/hubloo/internal/search/mocks"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	sessionmocks "github.com/hubloo/hubloo/internal/sessionservice/mocks"
	streammocks "github.com/hubloo/hubloo/internal/stream/mocks"
	"github.com/hubloo/hubloo/internal/task"
	runmocks "github.com/hubloo/hubloo/internal/taskrunservice/mocks"
	taskmocks "github.com/hubloo/hubloo/internal/taskservice/mocks"
	toolmocks "github.com/hubloo/hubloo/internal/tool/mocks"
	"github.com/hubloo/hubloo/internal/user"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
)

var demo = &hubloov1.Session{Id: "ses_1", Title: "Fix"}

// sessionAPI is the API over a mocked session service, whose user is owner.
type sessionAPI struct {
	sessions  *sessionmocks.SessionService
	cards     *cardmocks.Repository
	imports   *importermocks.Service
	modules   *modulemocks.Runner
	inspector *inspectormocks.Inspector
	identity  *identitymocks.Identity
	handler   http.Handler
}

func newSessionAPI(t *testing.T) *sessionAPI {
	t.Helper()
	a := &sessionAPI{
		sessions:  sessionmocks.NewSessionService(t),
		cards:     cardmocks.NewRepository(t),
		modules:   modulemocks.NewRunner(t),
		inspector: inspectormocks.NewInspector(t),
		identity:  identitymocks.NewIdentity(t),
		imports:   importermocks.NewService(t),
	}
	a.identity.EXPECT().UserID(mock.Anything).Return(owner, nil).Maybe()
	a.imports.EXPECT().MarkLive(mock.Anything, owner, mock.Anything).Return(nil).Maybe()
	a.handler = api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t),
		a.identity, projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), a.sessions, a.modules, a.inspector, a.imports, directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), a.cards, taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
	return a
}

// do sends a request with a JSON body, or none when body is empty.
func (a *sessionAPI) do(t *testing.T, method, path, body string) *httptest.ResponseRecorder {
	t.Helper()
	var reader io.Reader
	if body != "" {
		reader = strings.NewReader(body)
	}
	req := httptest.NewRequestWithContext(t.Context(), method, path, reader)
	rec := httptest.NewRecorder()
	a.handler.ServeHTTP(rec, req)
	return rec
}

func decode(t *testing.T, rec *httptest.ResponseRecorder, msg proto.Message) {
	t.Helper()
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), msg), rec.Body.String())
}

func TestCreateSessionAnswersTheSession(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().Create(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.CreateSessionRequest) bool {
		return r.GetCwd() == "/work" && r.GetText() == "hi" && r.GetSettings().GetEnv()["K"] == "v"
	})).Return(demo, nil)

	rec := a.do(t, http.MethodPost, "/v1/sessions", `{"cwd":"/work","text":"hi","settings":{"env":{"K":"v"}},"later":1}`)

	assert.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.CreateSessionResponse
	decode(t, rec, &got)
	assert.Equal(t, "ses_1", got.GetSession().GetId())
}

func TestARequestCanBeProtobuf(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().Send(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.SendMessageRequest) bool {
		return r.GetSessionId() == "ses_1" && r.GetText() == "hi" && r.GetClientMessageId() == "msg_1"
	})).Return(nil)
	body, err := proto.Marshal(&hubloov1.SendMessageRequest{SessionId: "other", Text: "hi", ClientMessageId: "msg_1"})
	require.NoError(t, err)
	req := httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/sessions/ses_1/messages", strings.NewReader(string(body)))
	req.Header.Set("Content-Type", api.ContentTypeProtobuf)
	req.Header.Set("Accept", api.ContentTypeProtobuf)
	rec := httptest.NewRecorder()

	a.handler.ServeHTTP(rec, req)

	assert.Equal(t, http.StatusOK, rec.Code)
	assert.Equal(t, api.ContentTypeProtobuf, rec.Header().Get("Content-Type"))
}

func TestTheSessionRoutesCallTheService(t *testing.T) {
	a := newSessionAPI(t)
	id := func(r interface{ GetSessionId() string }) bool { return r.GetSessionId() == "ses_1" }
	a.sessions.EXPECT().Get(mock.Anything, owner, "ses_1").Return(demo, nil)
	a.sessions.EXPECT().Update(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.UpdateSessionRequest) bool {
		return id(r) && r.GetTitle() == "New" && r.Model == nil && r.GetCommandId() == "cmd_1"
	})).Return(&hubloov1.UpdateSessionResponse{Session: demo}, nil)
	a.sessions.EXPECT().Interrupt(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.InterruptSessionRequest) bool { return id(r) })).Return(nil)
	a.sessions.EXPECT().Answer(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.AnswerPermissionRequest) bool {
		return id(r) && r.GetRequestId() == "per_1" && r.GetAllow()
	})).Return(nil)
	a.sessions.EXPECT().MarkRead(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.MarkReadRequest) bool { return id(r) })).Return(nil)
	a.sessions.EXPECT().Archive(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.ArchiveSessionRequest) bool { return id(r) })).Return(nil)
	a.sessions.EXPECT().Unarchive(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.UnarchiveSessionRequest) bool { return id(r) })).Return(nil)
	a.sessions.EXPECT().Stop(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.StopSessionRequest) bool { return id(r) })).Return(nil)
	a.sessions.EXPECT().Complete(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.CompleteSessionRequest) bool { return id(r) })).Return(demo, nil)
	a.sessions.EXPECT().Duplicate(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.DuplicateSessionRequest) bool {
		return id(r) && r.GetCommandId() == "cmd_2"
	})).Return(demo, nil)
	a.sessions.EXPECT().Delete(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.DeleteSessionRequest) bool {
		return id(r) && r.GetCommandId() == "cmd_3"
	})).Return(nil)

	for _, c := range []struct{ method, path, body string }{
		{http.MethodGet, "/v1/sessions/ses_1", ""},
		{http.MethodPatch, "/v1/sessions/ses_1", `{"title":"New","command_id":"cmd_1"}`},
		{http.MethodPost, "/v1/sessions/ses_1/interrupt", ""},
		{http.MethodPost, "/v1/sessions/ses_1/permissions/per_1", `{"allow":true}`},
		{http.MethodPost, "/v1/sessions/ses_1/read", "{}"},
		{http.MethodPost, "/v1/sessions/ses_1/archive", ""},
		{http.MethodPost, "/v1/sessions/ses_1/unarchive", ""},
		{http.MethodPost, "/v1/sessions/ses_1/stop", ""},
		{http.MethodPost, "/v1/sessions/ses_1/complete", ""},
		{http.MethodPost, "/v1/sessions/ses_1/duplicate", `{"command_id":"cmd_2"}`},
		{http.MethodPost, "/v1/sessions/ses_1/delete", `{"command_id":"cmd_3"}`},
	} {
		rec := a.do(t, c.method, c.path, c.body)

		assert.Equal(t, http.StatusOK, rec.Code, "%s %s: %s", c.method, c.path, rec.Body.String())
	}
}

func TestWithdrawingAMessageSaysWhetherItLeftTheQueue(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().Withdraw(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.WithdrawMessageRequest) bool {
		return r.GetSessionId() == "ses_1" && r.GetClientMessageId() == "msg_1"
	})).Return(true, nil)

	rec := a.do(t, http.MethodPost, "/v1/sessions/ses_1/messages/msg_1/withdraw", `{"client_message_id":"other"}`)

	assert.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	var got hubloov1.WithdrawMessageResponse
	decode(t, rec, &got)
	assert.True(t, got.GetWithdrawn())
}

func TestSendingAMessageNowSaysWhetherItStillWaited(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().SendNow(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.SendMessageNowRequest) bool {
		return r.GetSessionId() == "ses_1" && r.GetClientMessageId() == "msg_1"
	})).Return(true, nil)

	rec := a.do(t, http.MethodPost, "/v1/sessions/ses_1/messages/msg_1/send-now", `{"client_message_id":"other"}`)

	assert.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	var got hubloov1.SendMessageNowResponse
	decode(t, rec, &got)
	assert.True(t, got.GetSent())
	assert.Equal(t, http.StatusBadRequest, a.do(t, http.MethodPost, "/v1/sessions/ses_1/messages/msg_1/send-now", "{").Code)
}

func TestAStopCarriesTheMessagesTheAppShowedWaiting(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().Interrupt(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.InterruptSessionRequest) bool {
		return r.GetSessionId() == "ses_1" && slices.Equal(r.GetQueuedClientMessageIds(), []string{"msg_2", "msg_3"})
	})).Return(nil)

	rec := a.do(t, http.MethodPost, "/v1/sessions/ses_1/interrupt",
		`{"command_id":"cmd_1","queued_client_message_ids":["msg_2","msg_3"]}`)

	assert.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
}

func TestAMessageCarriesTheCardsTheAppShowedWaiting(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().Send(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.SendMessageRequest) bool {
		return r.GetSessionId() == "ses_1" && slices.Equal(r.GetAnswersCardIds(), []string{"crd_1", "crd_2"})
	})).Return(nil)

	rec := a.do(t, http.MethodPost, "/v1/sessions/ses_1/messages",
		`{"client_message_id":"msg_1","text":"Not now","answers_card_ids":["crd_1","crd_2"]}`)

	assert.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
}

func TestListSessionsReadsTheQuery(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().List(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.ListSessionsRequest) bool {
		return r.GetIncludeArchived() && r.GetPageSize() == 20 && r.GetPageToken() == "tok"
	})).Return(&hubloov1.ListSessionsResponse{Sessions: []*hubloov1.Session{demo}, Cursor: 7}, nil)

	rec := a.do(t, http.MethodGet, "/v1/sessions?include_archived=true&page_size=20&page_token=tok", "")

	assert.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.ListSessionsResponse
	decode(t, rec, &got)
	assert.Equal(t, int64(7), got.GetCursor())
	assert.Equal(t, http.StatusBadRequest, a.do(t, http.MethodGet, "/v1/sessions?page_size=-1", "").Code)
}

func TestTheSessionsAnsweredSayWhetherTheirConversationIsLive(t *testing.T) {
	a := newSessionAPI(t)
	a.imports = importermocks.NewService(t)
	a.handler = api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t),
		a.identity, projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), a.sessions, a.modules, a.inspector, a.imports, directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
	listed := &hubloov1.Session{Id: "ses_1", Imported: true}
	single := &hubloov1.Session{Id: "ses_2", Imported: true}
	a.sessions.EXPECT().List(mock.Anything, owner, mock.Anything).
		Return(&hubloov1.ListSessionsResponse{Sessions: []*hubloov1.Session{listed}}, nil)
	a.sessions.EXPECT().Get(mock.Anything, owner, "ses_2").Return(single, nil)
	a.imports.EXPECT().MarkLive(mock.Anything, owner, mock.Anything).RunAndReturn(
		func(_ context.Context, _ string, sessions ...*hubloov1.Session) error {
			for _, s := range sessions {
				s.IsLive = true
			}
			return nil
		})

	var list hubloov1.ListSessionsResponse
	decode(t, a.do(t, http.MethodGet, "/v1/sessions", ""), &list)
	var one hubloov1.GetSessionResponse
	decode(t, a.do(t, http.MethodGet, "/v1/sessions/ses_2", ""), &one)

	assert.True(t, list.GetSessions()[0].GetIsLive())
	assert.True(t, one.GetSession().GetIsLive())
}

func TestASessionWhoseLivenessCannotBeReadAnswersInternal(t *testing.T) {
	a := newSessionAPI(t)
	a.imports = importermocks.NewService(t)
	a.handler = api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t),
		a.identity, projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), a.sessions, a.modules, a.inspector, a.imports, directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
	a.sessions.EXPECT().List(mock.Anything, owner, mock.Anything).Return(&hubloov1.ListSessionsResponse{}, nil)
	a.sessions.EXPECT().Get(mock.Anything, owner, "ses_1").Return(demo, nil)
	a.sessions.EXPECT().Get(mock.Anything, owner, "gone").Return(nil, session.ErrNotFound)
	a.imports.EXPECT().MarkLive(mock.Anything, owner, mock.Anything).Return(errors.New("disk"))

	assert.Equal(t, http.StatusInternalServerError, a.do(t, http.MethodGet, "/v1/sessions", "").Code)
	assert.Equal(t, http.StatusInternalServerError, a.do(t, http.MethodGet, "/v1/sessions/ses_1", "").Code)
	assert.Equal(t, http.StatusNotFound, a.do(t, http.MethodGet, "/v1/sessions/gone", "").Code)
}

func TestListItemsReadsTheQuery(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().ListItems(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.ListItemsRequest) bool {
		return r.GetSessionId() == "ses_1" && r.GetBefore() == 40 && r.GetLimit() == 10
	})).Return(&hubloov1.ListItemsResponse{HasMore: true}, nil)

	rec := a.do(t, http.MethodGet, "/v1/sessions/ses_1/items?before=40&limit=10", "")

	assert.Equal(t, http.StatusOK, rec.Code)
	assert.Equal(t, http.StatusBadRequest, a.do(t, http.MethodGet, "/v1/sessions/ses_1/items?before=x", "").Code)
	assert.Equal(t, http.StatusBadRequest, a.do(t, http.MethodGet, "/v1/sessions/ses_1/items?limit=x", "").Code)
}

func TestListItemsReadsTheScopeOfItsAgent(t *testing.T) {
	a := newSessionAPI(t)
	scoped := func(scope hubloov1.AgentScope, agentID string) any {
		return mock.MatchedBy(func(r *hubloov1.ListItemsRequest) bool {
			return r.GetAgentScope() == scope && r.GetAgentId() == agentID
		})
	}
	a.sessions.EXPECT().ListItems(mock.Anything, owner, scoped(hubloov1.AgentScope_AGENT_SCOPE_MAIN, "")).
		Return(&hubloov1.ListItemsResponse{}, nil).Twice()
	a.sessions.EXPECT().ListItems(mock.Anything, owner, scoped(hubloov1.AgentScope_AGENT_SCOPE_AGENT, "toolu_1")).
		Return(&hubloov1.ListItemsResponse{}, nil).Once()
	a.sessions.EXPECT().ListItems(mock.Anything, owner, scoped(hubloov1.AgentScope_AGENT_SCOPE_UNSPECIFIED, "")).
		Return(&hubloov1.ListItemsResponse{}, nil).Times(4)

	for _, query := range []string{
		"agent_scope=AGENT_SCOPE_MAIN", "agent_scope=AGENT_SCOPE_AGENT&agent_id=toolu_1", "",
		"agent_scope=AGENT_SCOPE_LATER", "agent_scope=1", "agent_scope=9", "agent_scope=x1",
	} {
		assert.Equal(t, http.StatusOK, a.do(t, http.MethodGet, "/v1/sessions/ses_1/items?"+query, "").Code, query)
	}
}

func TestTheMenusRewindAndForkRoutesCallTheService(t *testing.T) {
	a := newSessionAPI(t)
	id := func(r interface{ GetSessionId() string }) bool { return r.GetSessionId() == "ses_1" }
	a.sessions.EXPECT().ListModels(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.ListModelsRequest) bool { return id(r) })).
		Return(&hubloov1.ListModelsResponse{Models: []*hubloov1.Model{{Id: "opus"}}}, nil)
	a.sessions.EXPECT().ListCommands(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.ListCommandsRequest) bool { return id(r) })).
		Return(&hubloov1.ListCommandsResponse{}, nil)
	a.sessions.EXPECT().SuggestFiles(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.SuggestFilesRequest) bool {
		return id(r) && r.GetQuery() == "ma" && r.GetLimit() == 20
	})).Return(&hubloov1.SuggestFilesResponse{Files: []*hubloov1.FileSuggestion{{Path: "main.go"}}}, nil)
	a.sessions.EXPECT().Rewind(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.RewindSessionRequest) bool {
		return id(r) && r.GetClientMessageId() == "msg_2" && r.GetMode() == hubloov1.RewindMode_REWIND_MODE_CODE
	})).Return(&hubloov1.RewindSessionResponse{Insertions: 3}, nil)
	a.sessions.EXPECT().Fork(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.ForkSessionRequest) bool {
		return id(r) && r.GetClientMessageId() == "msg_2"
	})).Return(&hubloov1.ForkSessionResponse{Session: demo}, nil)

	for _, c := range []struct{ method, path, body string }{
		{http.MethodGet, "/v1/sessions/ses_1/models", ""},
		{http.MethodGet, "/v1/sessions/ses_1/commands", ""},
		{http.MethodGet, "/v1/sessions/ses_1/files?query=ma&limit=20", ""},
		{http.MethodPost, "/v1/sessions/ses_1/rewind", `{"client_message_id":"msg_2","mode":"REWIND_MODE_CODE"}`},
		{http.MethodPost, "/v1/sessions/ses_1/fork", `{"client_message_id":"msg_2"}`},
	} {
		rec := a.do(t, c.method, c.path, c.body)

		assert.Equal(t, http.StatusOK, rec.Code, "%s %s: %s", c.method, c.path, rec.Body.String())
	}
	assert.Equal(t, http.StatusBadRequest, a.do(t, http.MethodGet, "/v1/sessions/ses_1/files?limit=x", "").Code)
	assert.Equal(t, http.StatusBadRequest, a.do(t, http.MethodPost, "/v1/sessions/ses_1/rewind", "{").Code)
	assert.Equal(t, http.StatusBadRequest, a.do(t, http.MethodPost, "/v1/sessions/ses_1/fork", "{").Code)
}

func TestListModulesAnswersTheBlocksOfASessionOfTheUser(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().Get(mock.Anything, owner, "ses_1").Return(demo, nil)
	a.sessions.EXPECT().Get(mock.Anything, owner, "ses_x").Return(nil, session.ErrNotFound)
	a.modules.EXPECT().States("ses_1").Return([]*hubloov1.ModuleState{{ModuleId: "git", SessionId: "ses_1"}})

	rec := a.do(t, http.MethodGet, "/v1/sessions/ses_1/modules", "")

	assert.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.ListModulesResponse
	decode(t, rec, &got)
	require.Len(t, got.GetModules(), 1)
	assert.Equal(t, "git", got.GetModules()[0].GetModuleId())
	unknown := a.do(t, http.MethodGet, "/v1/sessions/ses_x/modules", "")
	assert.Equal(t, http.StatusNotFound, unknown.Code)
	assert.Equal(t, "SESSION_NOT_FOUND", errorCode(t, unknown))
}

func TestAnActionGoesToTheModuleOfASessionOfTheUser(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().Get(mock.Anything, owner, "ses_1").Return(demo, nil)
	a.sessions.EXPECT().Get(mock.Anything, owner, "ses_x").Return(nil, session.ErrNotFound)
	a.inspector.EXPECT().Action(mock.Anything, owner, "ses_1", "git", "push").Return(nil).Once()
	a.inspector.EXPECT().Action(mock.Anything, owner, "ses_1", "git", "nope").Return(module.ErrActionNotFound).Once()
	a.inspector.EXPECT().Action(mock.Anything, owner, "ses_1", "nope", "push").Return(module.ErrModuleNotFound).Once()

	ran := a.do(t, http.MethodPost, "/v1/sessions/ses_1/modules/git/actions/push", "")
	noAction := a.do(t, http.MethodPost, "/v1/sessions/ses_1/modules/git/actions/nope", "")
	noModule := a.do(t, http.MethodPost, "/v1/sessions/ses_1/modules/nope/actions/push", "")
	noSession := a.do(t, http.MethodPost, "/v1/sessions/ses_x/modules/git/actions/push", "")

	assert.Equal(t, http.StatusOK, ran.Code)
	assert.Equal(t, http.StatusNotFound, noAction.Code)
	assert.Equal(t, "ACTION_NOT_FOUND", errorCode(t, noAction))
	assert.Equal(t, http.StatusNotFound, noModule.Code)
	assert.Equal(t, "MODULE_NOT_FOUND", errorCode(t, noModule))
	assert.Equal(t, "SESSION_NOT_FOUND", errorCode(t, noSession))
}

func TestViewTellsTheInspectorWhichSessionTheAppShows(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().Get(mock.Anything, owner, "ses_1").Return(demo, nil)
	a.sessions.EXPECT().Get(mock.Anything, owner, "ses_x").Return(nil, session.ErrNotFound)
	a.inspector.EXPECT().View("ses_1", true).Once()
	a.inspector.EXPECT().View("ses_1", false).Once()

	shown := a.do(t, http.MethodPost, "/v1/sessions/ses_1/view", `{"viewed":true}`)
	left := a.do(t, http.MethodPost, "/v1/sessions/ses_1/view", "")
	unknown := a.do(t, http.MethodPost, "/v1/sessions/ses_x/view", `{"viewed":true}`)
	invalid := a.do(t, http.MethodPost, "/v1/sessions/ses_1/view", `{"viewed":`)

	assert.Equal(t, http.StatusOK, shown.Code)
	assert.Equal(t, http.StatusOK, left.Code)
	assert.Equal(t, http.StatusNotFound, unknown.Code)
	assert.Equal(t, http.StatusBadRequest, invalid.Code)
}

func TestTheErrorsOfTheServiceAreEnvelopes(t *testing.T) {
	cases := []struct {
		err    error
		status int
		code   string
	}{
		{session.ErrNotFound, http.StatusNotFound, "SESSION_NOT_FOUND"},
		{fmt.Errorf("create the session: %w", task.ErrNotFound), http.StatusNotFound, "TASK_NOT_FOUND"},
		{user.ErrNotFound, http.StatusNotFound, "USER_NOT_FOUND"},
		{fmt.Errorf("%w: x", sessionservice.ErrPermissionNotFound), http.StatusNotFound, "PERMISSION_NOT_FOUND"},
		{fmt.Errorf("%w: the folder must be an absolute path", sessionservice.ErrInvalidArgument), http.StatusBadRequest, "INVALID_ARGUMENT"},
		{
			fmt.Errorf("%w: %w: image 2 cannot be decoded", sessionservice.ErrInvalidArgument, attachment.ErrInvalidImage),
			http.StatusBadRequest, "INVALID_IMAGE",
		},
		{sessionservice.ErrUnavailable, http.StatusServiceUnavailable, "EXECUTOR_UNAVAILABLE"},
		{
			fmt.Errorf("%w: resume: %w", sessionservice.ErrUnavailable, executor.ErrConversationNotFound),
			http.StatusConflict, "CONVERSATION_NOT_FOUND",
		},
		{sessionservice.ErrFolderMissing, http.StatusConflict, "FOLDER_MISSING"},
		{sessionservice.ErrShuttingDown, http.StatusServiceUnavailable, "SHUTTING_DOWN"},
		{fmt.Errorf("send: %w", sessionservice.ErrSessionLive), http.StatusConflict, "SESSION_LIVE"},
		{sessionservice.ErrUnsupported, http.StatusNotImplemented, "EXECUTOR_UNSUPPORTED"},
		{sessionservice.ErrArchived, http.StatusConflict, "SESSION_ARCHIVED"},
		{fmt.Errorf("rewind: %w: no such message", executor.ErrRefused), http.StatusConflict, "EXECUTOR_REFUSED"},
		{errors.New("disk"), http.StatusInternalServerError, "INTERNAL"},
	}
	for _, c := range cases {
		a := newSessionAPI(t)
		a.sessions.EXPECT().Get(mock.Anything, owner, "ses_1").Return(nil, c.err)

		rec := a.do(t, http.MethodGet, "/v1/sessions/ses_1", "")

		assert.Equal(t, c.status, rec.Code, c.code)
		assert.Equal(t, c.code, errorCode(t, rec))
		assert.NotContains(t, rec.Body.String(), "disk")
	}
}

func TestAnInvalidArgumentSaysWhyWithoutItsCodeNorItsWrapping(t *testing.T) {
	cases := map[error]string{
		fmt.Errorf("%w: malformed model", sessionservice.ErrInvalidArgument):                                          "malformed model",
		fmt.Errorf("create the session: %w", fmt.Errorf("%w: the folder is gone", sessionservice.ErrInvalidArgument)): "the folder is gone",
		fmt.Errorf("%w: %w", sessionservice.ErrInvalidArgument, errors.New("unknown kind")):                           "unknown kind",
		sessionservice.ErrInvalidArgument:                         "the request is not valid",
		fmt.Errorf("send: %w", sessionservice.ErrInvalidArgument): "the request is not valid",
	}
	for err, want := range cases {
		a := newSessionAPI(t)
		a.sessions.EXPECT().Get(mock.Anything, owner, "ses_1").Return(nil, err)

		rec := a.do(t, http.MethodGet, "/v1/sessions/ses_1", "")

		var got hubloov1.Error
		require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
		assert.Equal(t, "INVALID_ARGUMENT", got.GetCode())
		assert.Equal(t, want, got.GetMessage(), err.Error())
	}
}

func TestARefusedImageSaysWhichRuleItBreaks(t *testing.T) {
	a := newSessionAPI(t)
	err := fmt.Errorf("%w: %w: image 2 has more than 2000 pixels on a side",
		sessionservice.ErrInvalidArgument, attachment.ErrInvalidImage)
	a.sessions.EXPECT().Get(mock.Anything, owner, "ses_1").Return(nil, err)

	rec := a.do(t, http.MethodGet, "/v1/sessions/ses_1", "")

	var got hubloov1.Error
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
	assert.Equal(t, "INVALID_IMAGE", got.GetCode())
	assert.Equal(t, "image 2 has more than 2000 pixels on a side", got.GetMessage())
}

func TestABodyThatIsNotAMessageIsRefused(t *testing.T) {
	a := newSessionAPI(t)

	for _, path := range []string{
		"/v1/sessions", "/v1/sessions/ses_1/messages", "/v1/sessions/ses_1/interrupt",
		"/v1/sessions/ses_1/permissions/per_1", "/v1/sessions/ses_1/read", "/v1/sessions/ses_1/archive",
		"/v1/sessions/ses_1/unarchive", "/v1/sessions/ses_1/stop", "/v1/sessions/ses_1/complete",
		"/v1/sessions/ses_1/duplicate", "/v1/sessions/ses_1/delete",
		"/v1/sessions/ses_1/messages/msg_1/withdraw",
	} {
		rec := a.do(t, http.MethodPost, path, "{not json")

		assert.Equal(t, http.StatusBadRequest, rec.Code, path)
		assert.Equal(t, "INVALID_ARGUMENT", errorCode(t, rec))
	}
	assert.Equal(t, http.StatusBadRequest, a.do(t, http.MethodPatch, "/v1/sessions/ses_1", "[").Code)
	huge := a.do(t, http.MethodPost, "/v1/sessions/ses_1/interrupt", `{"command_id":"`+strings.Repeat("a", 5<<20)+`"}`)
	assert.Equal(t, http.StatusBadRequest, huge.Code)
	for _, path := range []string{"/v1/sessions", "/v1/sessions/ses_1/messages"} {
		rec := a.do(t, http.MethodPost, path, `{"text":"`+strings.Repeat("a", 25<<20)+`"}`)

		assert.Equal(t, http.StatusBadRequest, rec.Code, path)
	}
}

func TestAMessageCarriesImagesBeyondTheBoundOfOtherBodies(t *testing.T) {
	a := newSessionAPI(t)
	image := bytes.Repeat([]byte{0x89}, 3<<20)
	a.sessions.EXPECT().Send(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.SendMessageRequest) bool {
		return len(r.GetImages()) == 2 && bytes.Equal(r.GetImages()[1].GetData(), image)
	})).Return(nil)
	a.sessions.EXPECT().Create(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.CreateSessionRequest) bool {
		return len(r.GetImages()) == 2
	})).Return(demo, nil)
	images := []*hubloov1.ImageAttachment{{MediaType: "image/png", Data: image}, {MediaType: "image/png", Data: image}}
	send, err := protojson.Marshal(&hubloov1.SendMessageRequest{Text: "look", Images: images})
	require.NoError(t, err)
	create, err := protojson.Marshal(&hubloov1.CreateSessionRequest{Cwd: "/work", Images: images})
	require.NoError(t, err)

	assert.Equal(t, http.StatusOK, a.do(t, http.MethodPost, "/v1/sessions/ses_1/messages", string(send)).Code)
	assert.Equal(t, http.StatusOK, a.do(t, http.MethodPost, "/v1/sessions", string(create)).Code)
}

func TestABodyThatCannotBeReadIsRefused(t *testing.T) {
	a := newSessionAPI(t)
	req := httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/sessions", failingReader{})
	rec := httptest.NewRecorder()

	a.handler.ServeHTTP(rec, req)

	assert.Equal(t, http.StatusBadRequest, rec.Code)
}

type failingReader struct{}

func (failingReader) Read([]byte) (int, error) { return 0, errors.New("broken") }

func TestARequestOfNoUserIsRefused(t *testing.T) {
	ids := identitymocks.NewIdentity(t)
	ids.EXPECT().UserID(mock.Anything).Return("", identity.ErrUnauthenticated)
	handler := api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t), ids,
		projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), sessionmocks.NewSessionService(t), modulemocks.NewRunner(t), inspectormocks.NewInspector(t),
		importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
	req := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/sessions", nil)
	rec := httptest.NewRecorder()

	handler.ServeHTTP(rec, req)

	assert.Equal(t, http.StatusUnauthorized, rec.Code)
	assert.Equal(t, "UNAUTHENTICATED", errorCode(t, rec))
}

func TestARefusalOfTheAgentSaysWhyAndIsLogged(t *testing.T) {
	var logs bytes.Buffer
	a := newSessionAPI(t)
	a.handler = api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t),
		a.identity, projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), a.sessions, a.modules, a.inspector, a.imports,
		directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.New(&logs))
	refused := fmt.Errorf("fork the session: %w", &executor.RefusalError{Reason: "no message m9 of the user in the session"})
	long := &executor.RefusalError{Reason: strings.Repeat("é", 400)}
	a.sessions.EXPECT().Fork(mock.Anything, owner, mock.Anything).Return(nil, refused).Once()
	a.sessions.EXPECT().Fork(mock.Anything, owner, mock.Anything).Return(nil, long).Once()

	rec := a.do(t, http.MethodPost, "/v1/sessions/ses_1/fork", `{"client_message_id":"m9"}`)
	cut := a.do(t, http.MethodPost, "/v1/sessions/ses_1/fork", `{"client_message_id":"m9"}`)

	assert.Equal(t, http.StatusConflict, rec.Code)
	var got hubloov1.Error
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
	assert.Equal(t, "EXECUTOR_REFUSED", got.GetCode())
	assert.Equal(t, "the agent refused: no message m9 of the user in the session", got.GetMessage())
	assert.Contains(t, logs.String(), "the agent refused a request")
	assert.Contains(t, logs.String(), "no message m9 of the user in the session")
	require.NoError(t, protojson.Unmarshal(cut.Body.Bytes(), &got))
	assert.Less(t, len(got.GetMessage()), 550)
	assert.True(t, utf8.ValidString(got.GetMessage()))
	assert.True(t, strings.HasSuffix(got.GetMessage(), "é…"))
}

func TestAnswerCardRoute(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().AnswerCard(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.AnswerCardRequest) bool {
		return r.GetSessionId() == "ses_1" && r.GetCardId() == "crd_1" && r.GetCommandId() == "cmd_1" &&
			r.GetAnswer().GetApproval() != nil && r.GetAnswer().GetComment() == "go" && !r.GetDecline()
	})).Return(nil)

	rec := a.do(t, http.MethodPost, "/v1/sessions/ses_1/cards/crd_1/answer", `{"answer":{"approval":{},"comment":"go"},"command_id":"cmd_1"}`)

	assert.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
}

func TestAnswerCardNotWaitingIs409(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().AnswerCard(mock.Anything, owner, mock.Anything).Return(card.ErrCardNotWaiting)

	rec := a.do(t, http.MethodPost, "/v1/sessions/ses_1/cards/crd_1/answer", `{"answer":{"approval":{}}}`)

	assert.Equal(t, http.StatusConflict, rec.Code)
	assert.Contains(t, rec.Body.String(), "CARD_NOT_WAITING")
}

func TestTheFailuresOfACardAreTold(t *testing.T) {
	for err, want := range map[error]int{
		card.ErrCardNotFound:   http.StatusNotFound,
		card.ErrCardNotWaiting: http.StatusConflict,
		card.ErrInvalidAnswer:  http.StatusBadRequest,
	} {
		a := newSessionAPI(t)
		a.sessions.EXPECT().AnswerCard(mock.Anything, owner, mock.Anything).Return(fmt.Errorf("step: %w", err))

		rec := a.do(t, http.MethodPost, "/v1/sessions/ses_1/cards/crd_1/answer", `{"decline":true}`)

		assert.Equal(t, want, rec.Code, err.Error())
		assert.Contains(t, rec.Body.String(), err.Error())
	}
}

func TestActOnCardRoute(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().ActOnCard(mock.Anything, owner, mock.MatchedBy(func(r *hubloov1.ActOnCardRequest) bool {
		return r.GetSessionId() == "ses_1" && r.GetCardId() == "crd_1" && r.GetActionId() == "act_1" && r.GetCommandId() == "cmd_1"
	})).Return(nil)

	rec := a.do(t, http.MethodPost, "/v1/sessions/ses_1/cards/crd_1/actions/act_1", `{"command_id":"cmd_1"}`)

	assert.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
}

func TestAssetRouteServesTheBytesWithTheirType(t *testing.T) {
	a := newSessionAPI(t)
	a.cards.EXPECT().Asset(mock.Anything, owner, "ses_1", "ast_1").
		Return(card.Asset{ID: "ast_1", MediaType: "image/png", Size: 3}, []byte{1, 2, 3}, nil)

	rec := a.do(t, http.MethodGet, "/v1/sessions/ses_1/assets/ast_1", "")

	assert.Equal(t, http.StatusOK, rec.Code)
	assert.Equal(t, []byte{1, 2, 3}, rec.Body.Bytes())
	assert.Equal(t, "image/png", rec.Header().Get("Content-Type"))
	assert.Equal(t, "private, max-age=31536000, immutable", rec.Header().Get("Cache-Control"))
	assert.Equal(t, "nosniff", rec.Header().Get("X-Content-Type-Options"))
	assert.Equal(t, "default-src 'none'; sandbox", rec.Header().Get("Content-Security-Policy"))
	assert.Equal(t, "3", rec.Header().Get("Content-Length"))
}

func TestAssetRouteOfAnotherUserIs404(t *testing.T) {
	a := newSessionAPI(t)
	a.cards.EXPECT().Asset(mock.Anything, owner, "ses_1", "ast_1").Return(card.Asset{}, nil, card.ErrCardNotFound)

	rec := a.do(t, http.MethodGet, "/v1/sessions/ses_1/assets/ast_1", "")

	assert.Equal(t, http.StatusNotFound, rec.Code)
	assert.Contains(t, rec.Body.String(), "CARD_NOT_FOUND")
}

func TestAssetRouteWithoutIdentityIs401(t *testing.T) {
	ids := identitymocks.NewIdentity(t)
	ids.EXPECT().UserID(mock.Anything).Return("", identity.ErrUnauthenticated)
	handler := api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t), ids,
		projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), sessionmocks.NewSessionService(t), modulemocks.NewRunner(t),
		inspectormocks.NewInspector(t), importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t),
		cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())

	rec := serve(t, handler, "/v1/sessions/ses_1/assets/ast_1", "")

	assert.Equal(t, http.StatusUnauthorized, rec.Code)
	assert.Contains(t, rec.Body.String(), "UNAUTHENTICATED")
}

func TestAnAssetReadThatFailsIsInternalAndACancelledOneIsNot(t *testing.T) {
	a := newSessionAPI(t)
	a.cards.EXPECT().Asset(mock.Anything, owner, "ses_1", "ast_1").Return(card.Asset{}, nil, errors.New("disk")).Once()
	a.cards.EXPECT().Asset(mock.Anything, owner, "ses_1", "ast_2").Return(card.Asset{}, nil, fmt.Errorf("read: %w", context.Canceled)).Once()

	assert.Equal(t, http.StatusInternalServerError, a.do(t, http.MethodGet, "/v1/sessions/ses_1/assets/ast_1", "").Code)
	assert.Equal(t, 499, a.do(t, http.MethodGet, "/v1/sessions/ses_1/assets/ast_2", "").Code)
}

func TestAnInvalidAnswerIsRefusedWithoutQuotingIt(t *testing.T) {
	a := newSessionAPI(t)
	a.sessions.EXPECT().AnswerCard(mock.Anything, owner, mock.Anything).
		Return(fmt.Errorf("%w: %q is not a choice", card.ErrInvalidAnswer, "my secret"))

	rec := a.do(t, http.MethodPost, "/v1/sessions/ses_1/cards/crd_1/answer", `{"answer":{"text":"my secret"}}`)

	assert.Equal(t, http.StatusBadRequest, rec.Code)
	assert.Contains(t, rec.Body.String(), "the card refuses this answer")
	assert.NotContains(t, rec.Body.String(), "my secret")
}
