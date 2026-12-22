// Package task knows the tasks of the users: what there is to do, cut into sub-tasks, in spaces,
// with the criteria that say it is done, the comments of the user and the artefacts it produced.
package task

import (
	"context"
	"errors"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

var (
	// ErrSpaceNotFound is returned when the space does not exist for the user.
	ErrSpaceNotFound = errors.New("SPACE_NOT_FOUND")
	// ErrNotFound is returned when the task does not exist for the user.
	ErrNotFound = errors.New("TASK_NOT_FOUND")
	// ErrCriterionNotFound is returned when the task has no such criterion.
	ErrCriterionNotFound = errors.New("CRITERION_NOT_FOUND")
)

// NewTask is a task to create, to do, with nothing but its title.
type NewTask struct {
	// SpaceID is the space it is in.
	SpaceID string
	// ParentID is the task of that space it is a sub-task of; empty at the top.
	ParentID string
	// Title is its title.
	Title string
}

// NewArtefact is an artefact to add, or a version of the artefact of the same task, kind and name.
type NewArtefact struct {
	// TaskID is the task at the top that holds it.
	TaskID string
	// Kind is what it is.
	Kind hubloov1.ArtefactKind
	// Name is the name shown.
	Name string
	// File is the file of its bytes, as Files names it; empty for a link.
	File string
	// URL is the address of a link; empty for a file.
	URL string
	// MediaType is the media type of the file; empty for a link.
	MediaType string
	// Size is the size of the file, in bytes.
	Size int64
}

// Intention is why a task exists and what was decided for it.
type Intention struct {
	// Document is the whole of it, in Markdown, written for the agents.
	Document string
	// Wants and NotWants are what it wants and what it does not, a line each, for people.
	Wants, NotWants []string
}

// Repository stores the spaces and the tasks. Every call but AllFiles is scoped to a user: what
// another user holds does not exist. It gives the identifiers, and sets nothing in what it is given.
type Repository interface {
	// CreateSpace creates a space, the last of the user.
	CreateSpace(ctx context.Context, userID, name string) (*hubloov1.Space, error)
	// Spaces returns the spaces of the user in their order, with the counts and the status their
	// tasks at the top give them (SpaceStatus).
	Spaces(ctx context.Context, userID string) ([]*hubloov1.Space, error)
	// Space returns one space as Spaces does, or ErrSpaceNotFound.
	Space(ctx context.Context, userID, spaceID string) (*hubloov1.Space, error)
	// RenameSpace renames a space, or fails with ErrSpaceNotFound.
	RenameSpace(ctx context.Context, userID, spaceID, name string) error
	// PlaceSpace moves a space right before another, or last when beforeID is empty. It fails with
	// ErrSpaceNotFound when either does not exist.
	PlaceSpace(ctx context.Context, userID, spaceID, beforeID string) error
	// DeleteSpace deletes a space with everything it holds, or fails with ErrSpaceNotFound.
	DeleteSpace(ctx context.Context, userID, spaceID string) error

	// Create creates a task: the first at the top of its space, or the last of its parent. It fails
	// with ErrSpaceNotFound, or ErrNotFound for a parent the space does not hold.
	Create(ctx context.Context, userID string, t NewTask) (*hubloov1.Task, error)
	// Get returns a task, what it may wait for left out, or ErrNotFound.
	Get(ctx context.Context, userID, taskID string) (*hubloov1.Task, error)
	// List returns every task of a space, what they may wait for left out: those of one parent
	// follow their order. A space that does not exist holds none.
	List(ctx context.Context, userID, spaceID string) ([]*hubloov1.Task, error)
	// Update writes the title, the description, the status, the folders and the waits of a task, and
	// returns it as written, or fails with ErrNotFound for it or a task it waits for.
	Update(ctx context.Context, userID string, t *hubloov1.Task) (*hubloov1.Task, error)
	// Place moves a task right before another of the same parent, or last when beforeID is empty. It
	// fails with ErrNotFound when either does not exist there.
	Place(ctx context.Context, userID, taskID, beforeID string) error
	// Delete deletes a task with everything it holds, its sub-tasks included, or fails with
	// ErrNotFound.
	Delete(ctx context.Context, userID, taskID string) error

	// Revision returns the revision of a task, which grows each time what it says changes: its title,
	// its description, its intention, or the text of a criterion added, changed or deleted. Where it
	// stands, what it waits for and the rest leave it as it is. It fails with ErrNotFound.
	Revision(ctx context.Context, userID, taskID string) (int64, error)
	// Document returns the document of the intention of a task, empty without one, or ErrNotFound.
	Document(ctx context.Context, userID, taskID string) (string, error)
	// WriteIntention replaces the intention of a task, or fails with ErrNotFound.
	WriteIntention(ctx context.Context, userID, taskID string, in Intention) error
	// PutPullRequest adds a pull request, the last of the task, or gives the one of the same
	// repository and number its title and address. It fails with ErrNotFound.
	PutPullRequest(ctx context.Context, userID, taskID string, pr *hubloov1.TaskPullRequest) error

	// AddCriterion adds a criterion, the last of the task, not met, or fails with ErrNotFound.
	AddCriterion(ctx context.Context, userID, taskID, text string) (*hubloov1.TaskCriterion, error)
	// UpdateCriterion writes a criterion of the task, its proof an artefact that exists or none, or
	// fails with ErrCriterionNotFound.
	UpdateCriterion(ctx context.Context, userID, taskID string, c *hubloov1.TaskCriterion) error
	// DeleteCriterion deletes a criterion of the task, or fails with ErrCriterionNotFound.
	DeleteCriterion(ctx context.Context, userID, taskID, criterionID string) error

	// AddComment adds a comment to the task, or fails with ErrNotFound.
	AddComment(ctx context.Context, userID, taskID, text string) (*hubloov1.TaskComment, error)
	// Comments returns the comments of the task, the oldest first.
	Comments(ctx context.Context, userID, taskID string) ([]*hubloov1.TaskComment, error)

	// AddArtefact adds an artefact, or its next version, or fails with ErrNotFound. The path of the
	// artefact returned is its file, as Files names it.
	AddArtefact(ctx context.Context, userID string, a NewArtefact) (*hubloov1.Artefact, error)
	// Artefacts returns the artefacts a task holds at their latest version, the latest changed
	// first, their paths as AddArtefact returns them.
	Artefacts(ctx context.Context, userID, taskID string) ([]*hubloov1.Artefact, error)
	// AllFiles returns the files of every version of the artefacts of every user: what Files must
	// keep.
	AllFiles(ctx context.Context) ([]string, error)
}
