// Package taskservice runs the commands on the tasks of the users: it holds them to the rules of the
// tasks, keeps what they change with the events that announce it, and holds the files of the
// artefacts. Every call is scoped to a user.
package taskservice

import (
	"context"
	"errors"
	"io"

	"go.uber.org/fx"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Module provides the TaskService, which sweeps the files no artefact names as the service starts.
var Module = fx.Module("taskservice", fx.Provide(New))

var (
	// ErrInvalidArgument is returned for a request the app got wrong; its text says what.
	ErrInvalidArgument = errors.New("INVALID_ARGUMENT")
	// ErrCannotWait is returned for a task asked to wait for one it may not wait for
	// (Task.can_wait_for_ids).
	ErrCannotWait = errors.New("TASK_CANNOT_WAIT")
	// ErrTooManyFolders is returned for a second folder given to a sub-task that holds none.
	ErrTooManyFolders = errors.New("TOO_MANY_FOLDERS")
	// ErrFileTooLarge is returned for a file past MaxFile.
	ErrFileTooLarge = errors.New("FILE_TOO_LARGE")
)

const (
	// MaxTitle is the longest name of a space or an artefact, or title of a task, in characters.
	MaxTitle = 300
	// MaxText is the longest description, criterion or comment, in characters.
	MaxText = 100_000
	// MaxFile is the largest file of an artefact, in bytes.
	MaxFile = 4 << 30
)

// TaskService keeps the spaces and the tasks of the users. A command that creates something carries
// an identifier the app gave it, and applies once: given again, it answers what it created. The
// others say what must be, so a repeat changes nothing more. An argument past the limits, or left
// empty where a name is needed, is refused with ErrInvalidArgument, and what does not exist for the
// user with the errors of the task package.
type TaskService interface {
	// ListSpaces returns the spaces of the user in their order.
	ListSpaces(ctx context.Context, userID string) ([]*hubloov1.Space, error)
	// CreateSpace creates a space, the last of the user.
	CreateSpace(ctx context.Context, userID string, req *hubloov1.CreateSpaceRequest) (*hubloov1.Space, error)
	// UpdateSpace renames a space.
	UpdateSpace(ctx context.Context, userID string, req *hubloov1.UpdateSpaceRequest) (*hubloov1.Space, error)
	// PlaceSpace moves a space in the order of the user.
	PlaceSpace(ctx context.Context, userID string, req *hubloov1.PlaceSpaceRequest) error
	// DeleteSpace deletes a space for good, with its tasks and the files of their artefacts.
	DeleteSpace(ctx context.Context, userID, spaceID string) error

	// ListTasks returns every task of a space, those of one parent in their order.
	ListTasks(ctx context.Context, userID, spaceID string) ([]*hubloov1.Task, error)
	// GetTask returns a task with its comments and the artefacts of the task at its top, whose paths
	// are those of this machine.
	GetTask(ctx context.Context, userID, taskID string) (*hubloov1.GetTaskResponse, error)
	// CreateTask creates a task to do. The tasks above it follow (task.Follow).
	CreateTask(ctx context.Context, userID string, req *hubloov1.CreateTaskRequest) (*hubloov1.Task, error)
	// UpdateTask changes what the request sets of a task. The tasks above one whose status changes
	// follow, and those under one set done that are in review are done too. It refuses with
	// ErrCannotWait and ErrTooManyFolders.
	UpdateTask(ctx context.Context, userID string, req *hubloov1.UpdateTaskRequest) (*hubloov1.Task, error)
	// PlaceTask moves a task among those of its parent.
	PlaceTask(ctx context.Context, userID string, req *hubloov1.PlaceTaskRequest) error
	// DeleteTask deletes a task for good, with its sub-tasks, and the files of its artefacts when it
	// is at the top. The tasks above it follow.
	DeleteTask(ctx context.Context, userID, taskID string) error

	// AddCriterion adds a criterion to a task.
	AddCriterion(ctx context.Context, userID string, req *hubloov1.AddCriterionRequest) (*hubloov1.TaskCriterion, error)
	// UpdateCriterion changes what the request sets of a criterion.
	UpdateCriterion(ctx context.Context, userID string, req *hubloov1.UpdateCriterionRequest) (*hubloov1.TaskCriterion, error)
	// DeleteCriterion removes a criterion of a task.
	DeleteCriterion(ctx context.Context, userID, taskID, criterionID string) error
	// AddComment adds a comment of the user to a task.
	AddComment(ctx context.Context, userID string, req *hubloov1.AddCommentRequest) (*hubloov1.TaskComment, error)

	// AddLink adds a link to the artefacts of the task at the top of a task.
	AddLink(ctx context.Context, userID string, req *hubloov1.AddLinkRequest) (*hubloov1.Artefact, error)
	// AddFile adds the file of upload, whose bytes it reads from r, to the artefacts of the task at
	// the top of a task. It refuses a file past MaxFile with ErrFileTooLarge.
	AddFile(ctx context.Context, userID string, upload Upload, r io.Reader) (*hubloov1.Artefact, error)
}

// Upload is a file to add to the artefacts of a task.
type Upload struct {
	// TaskID is the task it is added to.
	TaskID string
	// Name is the name of the file.
	Name string
	// CommandID names the command.
	CommandID string
}
