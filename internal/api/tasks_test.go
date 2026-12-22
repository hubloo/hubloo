package api_test

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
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
	importermocks "github.com/hubloo/hubloo/internal/importer/mocks"
	inspectormocks "github.com/hubloo/hubloo/internal/inspector/mocks"
	"github.com/hubloo/hubloo/internal/machine/mocks"
	modulemocks "github.com/hubloo/hubloo/internal/module/mocks"
	projectmocks "github.com/hubloo/hubloo/internal/project/mocks"
	searchmocks "github.com/hubloo/hubloo/internal/search/mocks"
	"github.com/hubloo/hubloo/internal/sessionservice"
	sessionmocks "github.com/hubloo/hubloo/internal/sessionservice/mocks"
	streammocks "github.com/hubloo/hubloo/internal/stream/mocks"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskrunservice"
	runmocks "github.com/hubloo/hubloo/internal/taskrunservice/mocks"
	"github.com/hubloo/hubloo/internal/taskservice"
	taskmocks "github.com/hubloo/hubloo/internal/taskservice/mocks"
	toolmocks "github.com/hubloo/hubloo/internal/tool/mocks"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
)

// askTasks sends a request to the routes of the tasks, served by tasks.
func askTasks(t *testing.T, tasks taskservice.TaskService, method, path, body string) *httptest.ResponseRecorder {
	t.Helper()
	return askRuns(t, tasks, runmocks.NewTaskRunService(t), method, path, body)
}

// askRuns is askTasks with the executions of the tasks served by runs.
func askRuns(
	t *testing.T, tasks taskservice.TaskService, runs taskrunservice.TaskRunService, method, path, body string,
) *httptest.ResponseRecorder {
	t.Helper()
	handler := api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t), defaultUser,
		projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t),
		sessionmocks.NewSessionService(t), modulemocks.NewRunner(t), inspectormocks.NewInspector(t), importermocks.NewService(t),
		directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), tasks, runs, zerolog.Nop())
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, httptest.NewRequestWithContext(t.Context(), method, path, strings.NewReader(body)))
	return rec
}

func TestTheRoutesOfTheTasksReachTheService(t *testing.T) {
	space := &hubloov1.Space{Id: "spc_1", Name: "Home"}
	it := &hubloov1.Task{Id: "tsk_1", Title: "Task"}
	criterion := &hubloov1.TaskCriterion{Id: "crt_1", Text: "Met"}
	comment := &hubloov1.TaskComment{Id: "cmt_1", Text: "Hello"}
	artefact := &hubloov1.Artefact{Id: "art_1", Name: "a.txt"}
	same := func(want proto.Message) any {
		return mock.MatchedBy(func(got proto.Message) bool { return proto.Equal(want, got) })
	}
	for name, c := range map[string]struct {
		method, path, body string
		expect             func(m *taskmocks.TaskService_Expecter)
		want               proto.Message
	}{
		"list the spaces": {http.MethodGet, "/v1/spaces", "", func(m *taskmocks.TaskService_Expecter) {
			m.ListSpaces(mock.Anything, mock.Anything).Return([]*hubloov1.Space{space}, nil)
		}, &hubloov1.ListSpacesResponse{Spaces: []*hubloov1.Space{space}}},
		"create a space": {http.MethodPost, "/v1/spaces", `{"name":"Home","command_id":"c"}`, func(m *taskmocks.TaskService_Expecter) {
			m.CreateSpace(mock.Anything, mock.Anything, same(&hubloov1.CreateSpaceRequest{Name: "Home", CommandId: "c"})).Return(space, nil)
		}, &hubloov1.CreateSpaceResponse{Space: space}},
		"rename a space": {http.MethodPatch, "/v1/spaces/spc_1", `{"name":"Home"}`, func(m *taskmocks.TaskService_Expecter) {
			m.UpdateSpace(mock.Anything, mock.Anything, same(&hubloov1.UpdateSpaceRequest{SpaceId: "spc_1", Name: "Home"})).Return(space, nil)
		}, &hubloov1.UpdateSpaceResponse{Space: space}},
		"place a space": {http.MethodPost, "/v1/spaces/spc_1/place", `{"before_space_id":"spc_2"}`, func(m *taskmocks.TaskService_Expecter) {
			m.PlaceSpace(mock.Anything, mock.Anything, same(&hubloov1.PlaceSpaceRequest{SpaceId: "spc_1", BeforeSpaceId: "spc_2"})).Return(nil)
		}, &hubloov1.PlaceSpaceResponse{}},
		"delete a space": {http.MethodDelete, "/v1/spaces/spc_1", "", func(m *taskmocks.TaskService_Expecter) {
			m.DeleteSpace(mock.Anything, mock.Anything, "spc_1").Return(nil)
		}, &hubloov1.DeleteSpaceResponse{}},
		"list the tasks": {http.MethodGet, "/v1/spaces/spc_1/tasks", "", func(m *taskmocks.TaskService_Expecter) {
			m.ListTasks(mock.Anything, mock.Anything, "spc_1").Return([]*hubloov1.Task{it}, nil)
		}, &hubloov1.ListTasksResponse{Tasks: []*hubloov1.Task{it}}},
		"create a task": {http.MethodPost, "/v1/tasks", `{"space_id":"spc_1","title":"Task"}`, func(m *taskmocks.TaskService_Expecter) {
			m.CreateTask(mock.Anything, mock.Anything, same(&hubloov1.CreateTaskRequest{SpaceId: "spc_1", Title: "Task"})).Return(it, nil)
		}, &hubloov1.CreateTaskResponse{Task: it}},
		"get a task": {http.MethodGet, "/v1/tasks/tsk_1", "", func(m *taskmocks.TaskService_Expecter) {
			m.GetTask(mock.Anything, mock.Anything, "tsk_1").Return(&hubloov1.GetTaskResponse{Task: it}, nil)
		}, &hubloov1.GetTaskResponse{Task: it}},
		"read the intention": {http.MethodGet, "/v1/tasks/tsk_1/intention", "", func(m *taskmocks.TaskService_Expecter) {
			m.GetIntention(mock.Anything, mock.Anything, "tsk_1").Return("# Why", nil)
		}, &hubloov1.GetIntentionResponse{Document: "# Why"}},
		"place a task": {http.MethodPost, "/v1/tasks/tsk_1/place", "", func(m *taskmocks.TaskService_Expecter) {
			m.PlaceTask(mock.Anything, mock.Anything, same(&hubloov1.PlaceTaskRequest{TaskId: "tsk_1"})).Return(nil)
		}, &hubloov1.PlaceTaskResponse{}},
		"delete a task": {http.MethodDelete, "/v1/tasks/tsk_1", "", func(m *taskmocks.TaskService_Expecter) {
			m.DeleteTask(mock.Anything, mock.Anything, "tsk_1").Return(nil)
		}, &hubloov1.DeleteTaskResponse{}},
		"add a criterion": {http.MethodPost, "/v1/tasks/tsk_1/criteria", `{"text":"Met"}`, func(m *taskmocks.TaskService_Expecter) {
			m.AddCriterion(mock.Anything, mock.Anything, same(&hubloov1.AddCriterionRequest{TaskId: "tsk_1", Text: "Met"})).Return(criterion, nil)
		}, &hubloov1.AddCriterionResponse{Criterion: criterion}},
		"update a criterion": {http.MethodPatch, "/v1/tasks/tsk_1/criteria/crt_1", `{"done":true}`, func(m *taskmocks.TaskService_Expecter) {
			m.UpdateCriterion(mock.Anything, mock.Anything, same(&hubloov1.UpdateCriterionRequest{
				TaskId: "tsk_1", CriterionId: "crt_1", Done: proto.Bool(true),
			})).Return(criterion, nil)
		}, &hubloov1.UpdateCriterionResponse{Criterion: criterion}},
		"delete a criterion": {http.MethodDelete, "/v1/tasks/tsk_1/criteria/crt_1", "", func(m *taskmocks.TaskService_Expecter) {
			m.DeleteCriterion(mock.Anything, mock.Anything, "tsk_1", "crt_1").Return(nil)
		}, &hubloov1.DeleteCriterionResponse{}},
		"comment": {http.MethodPost, "/v1/tasks/tsk_1/comments", `{"text":"Hello"}`, func(m *taskmocks.TaskService_Expecter) {
			m.AddComment(mock.Anything, mock.Anything, same(&hubloov1.AddCommentRequest{TaskId: "tsk_1", Text: "Hello"})).Return(comment, nil)
		}, &hubloov1.AddCommentResponse{Comment: comment}},
		"add a link": {http.MethodPost, "/v1/tasks/tsk_1/artefacts", `{"url":"https://hubloo.com"}`, func(m *taskmocks.TaskService_Expecter) {
			m.AddLink(mock.Anything, mock.Anything, same(&hubloov1.AddLinkRequest{TaskId: "tsk_1", Url: "https://hubloo.com"})).Return(artefact, nil)
		}, &hubloov1.AddLinkResponse{Artefact: artefact}},
	} {
		t.Run(name, func(t *testing.T) {
			tasks := taskmocks.NewTaskService(t)
			c.expect(tasks.EXPECT())

			rec := askTasks(t, tasks, c.method, c.path, c.body)

			require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
			got := c.want.ProtoReflect().New().Interface()
			require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), got))
			assert.True(t, proto.Equal(c.want, got), "want %v, got %v", c.want, got)
		})
	}
}

func TestTheRoutesOfTheExecutionsReachTheirService(t *testing.T) {
	it := &hubloov1.Task{Id: "tsk_1", Execution: &hubloov1.TaskExecution{SessionId: "ses_1"}}
	same := func(want proto.Message) any {
		return mock.MatchedBy(func(got proto.Message) bool { return proto.Equal(want, got) })
	}
	for name, c := range map[string]struct {
		method, path, body string
		expect             func(m *runmocks.TaskRunService_Expecter)
		want               proto.Message
	}{
		"update a task": {http.MethodPatch, "/v1/tasks/tsk_1", `{"status":"TASK_STATUS_DONE"}`, func(m *runmocks.TaskRunService_Expecter) {
			m.UpdateTask(mock.Anything, mock.Anything, same(&hubloov1.UpdateTaskRequest{
				TaskId: "tsk_1", Status: hubloov1.TaskStatus_TASK_STATUS_DONE.Enum(),
			})).Return(it, nil)
		}, &hubloov1.UpdateTaskResponse{Task: it}},
		"start": {
			http.MethodPost, "/v1/tasks/tsk_1/execution", `{"mode":"TASK_EXECUTION_MODE_AGENTS","settings":{"model":"opus"},"command_id":"c"}`,
			func(m *runmocks.TaskRunService_Expecter) {
				m.Start(mock.Anything, mock.Anything, same(&hubloov1.StartExecutionRequest{
					TaskId: "tsk_1", Mode: hubloov1.TaskExecutionMode_TASK_EXECUTION_MODE_AGENTS,
					Settings: &hubloov1.SessionSettings{Model: "opus"}, CommandId: "c",
				})).Return(it, nil)
			}, &hubloov1.StartExecutionResponse{Task: it},
		},
		"pause": {http.MethodPost, "/v1/tasks/tsk_1/execution/pause", "", func(m *runmocks.TaskRunService_Expecter) {
			m.Pause(mock.Anything, mock.Anything, "tsk_1").Return(it, nil)
		}, &hubloov1.PauseExecutionResponse{Task: it}},
		"resume": {http.MethodPost, "/v1/tasks/tsk_1/execution/resume", "", func(m *runmocks.TaskRunService_Expecter) {
			m.ResumeExecution(mock.Anything, mock.Anything, "tsk_1").Return(it, nil)
		}, &hubloov1.ResumeExecutionResponse{Task: it}},
	} {
		t.Run(name, func(t *testing.T) {
			runs := runmocks.NewTaskRunService(t)
			c.expect(runs.EXPECT())

			rec := askRuns(t, taskmocks.NewTaskService(t), runs, c.method, c.path, c.body)

			require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
			got := c.want.ProtoReflect().New().Interface()
			require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), got))
			assert.True(t, proto.Equal(c.want, got), "want %v, got %v", c.want, got)
		})
	}
}

func TestTheFileOfAnArtefactIsTheBody(t *testing.T) {
	tasks := taskmocks.NewTaskService(t)
	var content []byte
	tasks.EXPECT().AddFile(mock.Anything, mock.Anything, taskservice.Upload{TaskID: "tsk_1", Name: "Map 1.png", CommandID: "c"}, mock.Anything).
		Run(func(_ context.Context, _ string, _ taskservice.Upload, r io.Reader) {
			var err error
			content, err = io.ReadAll(r)
			require.NoError(t, err)
		}).Return(&hubloov1.Artefact{Id: "art_1"}, nil)

	rec := askTasks(t, tasks, http.MethodPost, "/v1/tasks/tsk_1/artefacts/file?name=Map%201.png&command_id=c", "bytes")

	require.Equal(t, http.StatusOK, rec.Code)
	assert.Equal(t, "bytes", string(content))
}

func TestTheErrorsOfTheTasksHaveTheirCodes(t *testing.T) {
	for _, c := range []struct {
		err    error
		status int
		code   string
	}{
		{task.ErrNotFound, http.StatusNotFound, "TASK_NOT_FOUND"},
		{taskservice.ErrCannotWait, http.StatusConflict, "TASK_CANNOT_WAIT"},
		{taskservice.ErrTooManyFolders, http.StatusConflict, "TOO_MANY_FOLDERS"},
		{taskservice.ErrInvalidArgument, http.StatusBadRequest, "INVALID_ARGUMENT"},
		{sessionservice.ErrInvalidArgument, http.StatusBadRequest, "INVALID_ARGUMENT"},
		{taskrun.ErrRunning, http.StatusConflict, "EXECUTION_RUNNING"},
		{taskrun.ErrNotRunning, http.StatusConflict, "EXECUTION_NOT_RUNNING"},
		{taskrun.ErrNothingToExecute, http.StatusConflict, "NOTHING_TO_EXECUTE"},
		{taskrun.ErrNoFolder, http.StatusConflict, "TASK_WITHOUT_FOLDER"},
		{errors.New("disk"), http.StatusInternalServerError, "INTERNAL"},
	} {
		runs := runmocks.NewTaskRunService(t)
		runs.EXPECT().UpdateTask(mock.Anything, mock.Anything, mock.Anything).Return(nil, c.err)

		rec := askRuns(t, taskmocks.NewTaskService(t), runs, http.MethodPatch, "/v1/tasks/tsk_1", "")

		assert.Equal(t, c.status, rec.Code)
		var got hubloov1.Error
		require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
		assert.Equal(t, c.code, got.GetCode())
	}
}

func TestTheTasksRefuseABodyThatIsNotAMessage(t *testing.T) {
	for _, route := range []struct{ method, path string }{
		{http.MethodPost, "/v1/spaces"},
		{http.MethodPatch, "/v1/spaces/spc_1"},
		{http.MethodPost, "/v1/spaces/spc_1/place"},
		{http.MethodPost, "/v1/tasks"},
		{http.MethodPatch, "/v1/tasks/tsk_1"},
		{http.MethodPost, "/v1/tasks/tsk_1/place"},
		{http.MethodPost, "/v1/tasks/tsk_1/execution"},
		{http.MethodPost, "/v1/tasks/tsk_1/criteria"},
		{http.MethodPatch, "/v1/tasks/tsk_1/criteria/crt_1"},
		{http.MethodPost, "/v1/tasks/tsk_1/comments"},
		{http.MethodPost, "/v1/tasks/tsk_1/artefacts"},
	} {
		rec := askTasks(t, taskmocks.NewTaskService(t), route.method, route.path, "{")

		assert.Equal(t, http.StatusBadRequest, rec.Code, route.path)
	}
}
