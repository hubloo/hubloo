package api

import (
	"errors"
	"net/http"

	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskrunservice"
	"github.com/hubloo/hubloo/internal/taskservice"
	"github.com/hubloo/hubloo/internal/user"
)

// taskRoutes serve the routes of the TaskService, for the person the request acts for.
type taskRoutes struct {
	tasks taskservice.TaskService
	runs  taskrunservice.TaskRunService
	enc   encoder
}

// taskFailures are how the API answers the errors of the tasks.
var taskFailures = []failure{
	{task.ErrSpaceNotFound, http.StatusNotFound, "the space does not exist"},
	{task.ErrNotFound, http.StatusNotFound, "the task does not exist"},
	{task.ErrCriterionNotFound, http.StatusNotFound, "the task has no such criterion"},
	{user.ErrNotFound, http.StatusNotFound, "the user does not exist"},
	{taskservice.ErrCannotWait, http.StatusConflict, "the task cannot wait for that one"},
	{taskservice.ErrTooManyFolders, http.StatusConflict, "a sub-task without sub-tasks has one folder"},
	{taskservice.ErrFileTooLarge, http.StatusRequestEntityTooLarge, "the file is too large"},
	{taskservice.ErrInvalidArgument, http.StatusBadRequest, ""},
	{taskrun.ErrRunning, http.StatusConflict, "the execution of the task already runs"},
	{taskrun.ErrNotRunning, http.StatusConflict, "the task has no execution under way"},
	{taskrun.ErrNothingToExecute, http.StatusConflict, "the task has no sub-task to do that can start, or its sub-tasks hold sub-tasks"},
	{taskrun.ErrNoFolder, http.StatusConflict, "the task and its sub-tasks have no folder"},
	// The settings and the folder an execution starts with are refused as those of a session.
	{sessionservice.ErrInvalidArgument, http.StatusBadRequest, ""},
}

// handlers returns the handler of each route of the TaskService, by pattern.
func (t taskRoutes) handlers() map[string]http.HandlerFunc {
	return map[string]http.HandlerFunc{
		"GET /v1/spaces": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			spaces, err := t.tasks.ListSpaces(r.Context(), userID)
			return &hubloov1.ListSpacesResponse{Spaces: spaces}, err
		}),
		"POST /v1/spaces": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.CreateSpaceRequest{}
			if err := t.decode(r, req); err != nil {
				return nil, err
			}
			space, err := t.tasks.CreateSpace(r.Context(), userID, req)
			return &hubloov1.CreateSpaceResponse{Space: space}, err
		}),
		"PATCH /v1/spaces/{space_id}": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.UpdateSpaceRequest{}
			if err := t.decode(r, req); err != nil {
				return nil, err
			}
			req.SpaceId = r.PathValue("space_id")
			space, err := t.tasks.UpdateSpace(r.Context(), userID, req)
			return &hubloov1.UpdateSpaceResponse{Space: space}, err
		}),
		"POST /v1/spaces/{space_id}/place": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.PlaceSpaceRequest{}
			if err := t.decode(r, req); err != nil {
				return nil, err
			}
			req.SpaceId = r.PathValue("space_id")
			return &hubloov1.PlaceSpaceResponse{}, t.tasks.PlaceSpace(r.Context(), userID, req)
		}),
		"DELETE /v1/spaces/{space_id}": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			return &hubloov1.DeleteSpaceResponse{}, t.tasks.DeleteSpace(r.Context(), userID, r.PathValue("space_id"))
		}),
		"GET /v1/spaces/{space_id}/tasks": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			listed, err := t.tasks.ListTasks(r.Context(), userID, r.PathValue("space_id"))
			return &hubloov1.ListTasksResponse{Tasks: listed}, err
		}),
		"POST /v1/tasks": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.CreateTaskRequest{}
			if err := t.decode(r, req); err != nil {
				return nil, err
			}
			created, err := t.tasks.CreateTask(r.Context(), userID, req)
			return &hubloov1.CreateTaskResponse{Task: created}, err
		}),
		"GET /v1/tasks/{task_id}": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			return t.tasks.GetTask(r.Context(), userID, r.PathValue("task_id"))
		}),
		"PATCH /v1/tasks/{task_id}": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.UpdateTaskRequest{}
			if err := t.decode(r, req); err != nil {
				return nil, err
			}
			req.TaskId = r.PathValue("task_id")
			// A status the user sets may stop the agents of the task.
			updated, err := t.runs.UpdateTask(r.Context(), userID, req)
			return &hubloov1.UpdateTaskResponse{Task: updated}, err
		}),
		"POST /v1/tasks/{task_id}/place": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.PlaceTaskRequest{}
			if err := t.decode(r, req); err != nil {
				return nil, err
			}
			req.TaskId = r.PathValue("task_id")
			return &hubloov1.PlaceTaskResponse{}, t.tasks.PlaceTask(r.Context(), userID, req)
		}),
		"DELETE /v1/tasks/{task_id}": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			return &hubloov1.DeleteTaskResponse{}, t.tasks.DeleteTask(r.Context(), userID, r.PathValue("task_id"))
		}),
		"GET /v1/tasks/{task_id}/intention": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			document, err := t.tasks.GetIntention(r.Context(), userID, r.PathValue("task_id"))
			return &hubloov1.GetIntentionResponse{Document: document}, err
		}),
		"POST /v1/tasks/{task_id}/execution": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.StartExecutionRequest{}
			if err := t.decode(r, req); err != nil {
				return nil, err
			}
			req.TaskId = r.PathValue("task_id")
			started, err := t.runs.Start(r.Context(), userID, req)
			return &hubloov1.StartExecutionResponse{Task: started}, err
		}),
		"POST /v1/tasks/{task_id}/execution/pause": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			it, err := t.runs.Pause(r.Context(), userID, r.PathValue("task_id"))
			return &hubloov1.PauseExecutionResponse{Task: it}, err
		}),
		"POST /v1/tasks/{task_id}/execution/resume": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			it, err := t.runs.ResumeExecution(r.Context(), userID, r.PathValue("task_id"))
			return &hubloov1.ResumeExecutionResponse{Task: it}, err
		}),
		"POST /v1/tasks/{task_id}/criteria": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.AddCriterionRequest{}
			if err := t.decode(r, req); err != nil {
				return nil, err
			}
			req.TaskId = r.PathValue("task_id")
			added, err := t.tasks.AddCriterion(r.Context(), userID, req)
			return &hubloov1.AddCriterionResponse{Criterion: added}, err
		}),
		"PATCH /v1/tasks/{task_id}/criteria/{criterion_id}": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.UpdateCriterionRequest{}
			if err := t.decode(r, req); err != nil {
				return nil, err
			}
			req.TaskId, req.CriterionId = r.PathValue("task_id"), r.PathValue("criterion_id")
			updated, err := t.tasks.UpdateCriterion(r.Context(), userID, req)
			return &hubloov1.UpdateCriterionResponse{Criterion: updated}, err
		}),
		"DELETE /v1/tasks/{task_id}/criteria/{criterion_id}": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			return &hubloov1.DeleteCriterionResponse{},
				t.tasks.DeleteCriterion(r.Context(), userID, r.PathValue("task_id"), r.PathValue("criterion_id"))
		}),
		"POST /v1/tasks/{task_id}/comments": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.AddCommentRequest{}
			if err := t.decode(r, req); err != nil {
				return nil, err
			}
			req.TaskId = r.PathValue("task_id")
			added, err := t.tasks.AddComment(r.Context(), userID, req)
			return &hubloov1.AddCommentResponse{Comment: added}, err
		}),
		"POST /v1/tasks/{task_id}/artefacts": t.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.AddLinkRequest{}
			if err := t.decode(r, req); err != nil {
				return nil, err
			}
			req.TaskId = r.PathValue("task_id")
			added, err := t.tasks.AddLink(r.Context(), userID, req)
			return &hubloov1.AddLinkResponse{Artefact: added}, err
		}),
	}
}

// addFile serves POST /v1/tasks/{task_id}/artefacts/file: the body is the file, read as it comes, and
// the query names it.
func (t taskRoutes) addFile(w http.ResponseWriter, r *http.Request) {
	t.serve(func(r *http.Request, userID string) (proto.Message, error) {
		query := r.URL.Query()
		return t.tasks.AddFile(r.Context(), userID, taskservice.Upload{
			TaskID: r.PathValue("task_id"), Name: query.Get("name"), CommandID: query.Get("command_id"),
		}, r.Body)
	})(w, r)
}

// serve answers what fn returns for the person of the request, or how its error reads.
func (t taskRoutes) serve(fn func(r *http.Request, userID string) (proto.Message, error)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		userID, err := identity.UserFrom(r.Context())
		if err != nil {
			t.enc.unauthenticated(w, r)
			return
		}
		msg, err := fn(r, userID)
		if err == nil {
			t.enc.message(w, r, http.StatusOK, msg)
			return
		}
		for _, f := range taskFailures {
			if !errors.Is(err, f.err) {
				continue
			}
			message := f.message
			if message == "" {
				message = reason(err, f.err.Error())
			}
			t.enc.error(w, r, f.status, f.err.Error(), message)
			return
		}
		t.enc.failure(w, r, err, "answer a request on the tasks")
	}
}

// decode reads the body of r into msg as sessionRoutes.decode does, in the errors of the tasks.
func (t taskRoutes) decode(r *http.Request, msg proto.Message) error {
	return decodeBody(r, msg, maxBody, taskservice.ErrInvalidArgument)
}
