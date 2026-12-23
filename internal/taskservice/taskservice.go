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
	"github.com/hubloo/hubloo/internal/store"
)

// Module provides the TaskService, which sweeps the files no artefact names as the service starts,
// the Agents, for the tools of the agents, and the Links, for the sessions.
var Module = fx.Module("taskservice", fx.Provide(New, NewAgents, NewLinks))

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
	// DeleteSpace deletes a space for good, with its tasks and the files of their artefacts. The chats
	// of its tasks stay, as those of a task DeleteTask deletes.
	DeleteSpace(ctx context.Context, userID, spaceID string) error

	// ListTasks returns every task of a space, those of one parent in their order.
	ListTasks(ctx context.Context, userID, spaceID string) ([]*hubloov1.Task, error)
	// GetTask returns a task with its comments and the artefacts of the task at its top, whose paths
	// are those of this machine.
	GetTask(ctx context.Context, userID, taskID string) (*hubloov1.GetTaskResponse, error)
	// GetIntention returns the document of the intention of a task, empty without one.
	GetIntention(ctx context.Context, userID, taskID string) (string, error)
	// CreateTask creates a task to do. The tasks above it follow (task.Follow).
	CreateTask(ctx context.Context, userID string, req *hubloov1.CreateTaskRequest) (*hubloov1.Task, error)
	// UpdateTask changes what the request sets of a task. The tasks above one whose status changes
	// follow, and those under one set done that are in review are done too. It refuses with
	// ErrCannotWait and ErrTooManyFolders.
	UpdateTask(ctx context.Context, userID string, req *hubloov1.UpdateTaskRequest) (*hubloov1.Task, error)
	// PlaceTask moves a task among those of its parent.
	PlaceTask(ctx context.Context, userID string, req *hubloov1.PlaceTaskRequest) error
	// DeleteTask deletes a task for good, with its sub-tasks, and the files of its artefacts when it
	// is at the top. The tasks above it follow. The chats of the tasks deleted stay, as ordinary
	// sessions, their agents stopped, but for their small chats, which go with them (Chats).
	DeleteTask(ctx context.Context, userID, taskID string) error

	// AddCriterion adds a criterion to a task.
	AddCriterion(ctx context.Context, userID string, req *hubloov1.AddCriterionRequest) (*hubloov1.TaskCriterion, error)
	// UpdateCriterion changes what the request sets of a criterion. One no longer met loses its proof.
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

// Chats are the sessions that are chats of the tasks, which outlive them but for the small ones.
type Chats interface {
	// Unlink makes the chats of the tasks taskIDs ordinary sessions, and deletes their small chats, in
	// the unit of work of tx. It returns them all, with the events that tell it, journaled there.
	Unlink(ctx context.Context, tx store.Tx, userID string, taskIDs []string) (sessionIDs []string, events []*hubloov1.Event, err error)
	// StopBehind stops the agents of the sessions Unlink returned, behind the answer: the next message
	// of one that stays starts it again, with neither the text nor the tools of a task.
	StopBehind(userID string, sessionIDs []string)
}

// Links are what the sessions ask of the tasks they are chats of. Each call belongs to the unit of work
// of tx, and returns the events it journaled there.
type Links interface {
	// Title returns the title of a task, for what the service says of it to an agent. It fails with
	// task.ErrNotFound.
	Title(ctx context.Context, tx store.Tx, userID, taskID string) (string, error)
	// Linked tells that a session became a chat of a task, or was one and is gone: the task shows
	// another chat (Task.session_id). It fails with task.ErrNotFound.
	Linked(ctx context.Context, tx store.Tx, userID, taskID string) ([]*hubloov1.Event, error)
	// Answered tells that the user wrote in the session sessionID, a chat of a task: a blocked one goes
	// back to running, and the tasks above it follow. In the one chat of an execution, it is the
	// sub-task the chat does. One blocked by a sub-task, whose question is in the chat of that one, and
	// any other keep their status, which their agent changes.
	Answered(ctx context.Context, tx store.Tx, userID, sessionID, taskID string) ([]*hubloov1.Event, error)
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
