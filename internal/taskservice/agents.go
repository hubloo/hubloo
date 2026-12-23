package taskservice

import (
	"context"
	"errors"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
)

// ErrRefused is returned to an agent that asked what it may not have: the text after its code says why
// in words the agent can act on.
var ErrRefused = errors.New("TASK_REFUSED")

// Agent is the agent of a session of a task, on whose behalf its tools act.
type Agent struct {
	// UserID owns the session and the task.
	UserID string
	// SessionID is the session.
	SessionID string
	// TaskID is the task the session is a chat of.
	TaskID string
	// Role is what the session does for it.
	Role hubloov1.TaskRole
}

// Agents is what the agents of the sessions of the tasks do to them. An agent reaches the tasks of
// one tree alone, that of the task at the top of the one of its session; an empty task identifier
// names the latter. What it may not have is refused with ErrRefused, and an argument past the limits
// with ErrInvalidArgument. An agent deletes nothing, writes no comment and starts no execution.
type Agents interface {
	// Read returns everything a task holds, with the intentions of those above it.
	Read(ctx context.Context, by Agent, taskID string) (*Reading, error)
	// Update changes a task and returns its revision (task.Repository.Revision). A change of its title,
	// its description or its criteria is refused when what the task says changed since the revision the
	// agent read. A worker changes its own task alone, never its status, and an orchestrator sets none
	// while its execution is under way, nor any task done.
	Update(ctx context.Context, by Agent, change Change) (int64, error)
	// WriteIntention replaces the intention of a task and returns its revision, refused as Update
	// refuses a change of the title.
	WriteIntention(ctx context.Context, by Agent, change IntentionChange) (int64, error)
	// AddSubtasks adds sub-tasks to the task parentID, all or none, the last ones in their order, and
	// returns them. One that names no folder takes the only one of that task, and is refused when it has
	// several.
	AddSubtasks(ctx context.Context, by Agent, parentID string, subtasks []Subtask) ([]*hubloov1.Task, error)
	// AddFolders adds the folders at paths to those of a task, which keeps the ones it has, and tells what
	// became of each. It is the one way for an agent to give the tasks a folder the user did not choose, so
	// its tool is given to the small chat alone and follows the permission mode of its session. A folder the
	// tasks the agent reaches do not hold has to lie in a git repository, and not in a linked worktree; one
	// left out keeps none of the others from the task. A sub-task without sub-tasks that would hold several
	// is refused them all.
	AddFolders(ctx context.Context, by Agent, taskID string, paths []string) (*FoldersAdded, error)
	// AddArtefact adds a copy of a file of the machine, or a link, to the artefacts of the task at the
	// top, or their next version.
	AddArtefact(ctx context.Context, by Agent, add Addition) (*hubloov1.Artefact, error)
	// ProveCriterion records that an artefact proves a criterion, which is met then, and returns the
	// task it is of. A worker proves those of its own task, and of the tasks above and under it.
	ProveCriterion(ctx context.Context, by Agent, criterionID, artefactID string) (*hubloov1.Task, error)
	// RecordPullRequest adds the pull request at an address to a task, or renames it, and returns it.
	RecordPullRequest(ctx context.Context, by Agent, taskID, url, title string) (*hubloov1.TaskPullRequest, error)
}

// Reading is what an agent reads of a task.
type Reading struct {
	// Task is the task.
	Task *hubloov1.Task
	// Revision is the one Update and WriteIntention ask for.
	Revision int64
	// Document is the document of its intention.
	Document string
	// Space is the name of the space it is in.
	Space string
	// Above are the tasks above it, from the top.
	Above []Above
	// Tree holds its sub-tasks, and the tasks it waits for.
	Tree *task.Tree
	// Folder is the folder of the user a chat of the task works in, whatever the worksite prepared for
	// it; empty for the sessions of an execution and the small chat.
	Folder string
	// OtherFolders are those the agent of a chat, or of the small one, is given to read besides
	// (OtherFolders); empty for the sessions of an execution.
	OtherFolders []string
	// Artefacts are those of the task at the top, the latest changed first.
	Artefacts []*hubloov1.Artefact
	// Comments are those of the task, the oldest first.
	Comments []*hubloov1.TaskComment
}

// Above is a task above the one read.
type Above struct {
	Task *hubloov1.Task
	// Document is the document of its intention.
	Document string
}

// Change is what an agent changes of a task; what is nil stays as it is.
type Change struct {
	// TaskID is the task.
	TaskID string
	// Revision is the one the agent read, needed to change a text.
	Revision int64
	// Title, Description and Status are those of the task.
	Title, Description *string
	Status             *hubloov1.TaskStatus
	// BlockedReason is what blocks the task, needed to set it blocked.
	BlockedReason *string
	// Folders are the absolute paths of all its folders, each one a task the agent reaches holds, the one
	// its session works for, or a place inside one of them.
	Folders *[]string
	// WaitsFor are the identifiers of all the tasks it waits for.
	WaitsFor *[]string
	// Criteria are those to add or to rewrite.
	Criteria []Criterion
}

// Criterion is a criterion an agent writes. One rewritten in other words is no longer met.
type Criterion struct {
	// ID is the criterion to rewrite; empty for a new one, the last of the task.
	ID string
	// Text is its text.
	Text string
}

// IntentionChange is the intention an agent writes.
type IntentionChange struct {
	// TaskID is the task.
	TaskID string
	// Revision is the one the agent read.
	Revision int64
	task.Intention
	// Criteria are those to add or to rewrite with it.
	Criteria []Criterion
}

// Subtask is a sub-task an agent adds.
type Subtask struct {
	// Key names it for the others added with it; empty for one no other waits for.
	Key string
	// Title and Description are those of the task.
	Title, Description string
	// Intention is its intention; one without a document is left out.
	Intention task.Intention
	// Criteria are the texts of its criteria.
	Criteria []string
	// Folder is the absolute path of its folder, as those of a Change; empty for the only one of the task
	// it is added to.
	Folder string
	// WaitsFor are the tasks it waits for: the keys of others added with it, or identifiers.
	WaitsFor []string
}

// FoldersAdded is what became of the folders an agent asked to add to a task.
type FoldersAdded struct {
	// Task is the task, with the folders it holds now.
	Task *hubloov1.Task
	// Added are those it did not hold, Held those it held already.
	Added, Held []*hubloov1.TaskFolder
	// LeftOut says of each of the others, in words the agent can act on, why it was not added.
	LeftOut []string
}

// Addition is an artefact an agent adds: the file at Path, or the link to URL.
type Addition struct {
	// Path is the absolute path of a file of the machine.
	Path string
	// URL is a web address.
	URL string
	// Name is the name shown; that of the file, or the host of the address, when empty.
	Name string
}
