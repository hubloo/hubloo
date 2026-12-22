// Package taskrun knows the executions of the tasks: which sub-tasks an execution took in, where each
// stands, the sessions that do them, and the rules that say what is ready, where the task stands and
// what the session that drives the execution has to be told.
package taskrun

import (
	"context"
	"errors"
	"slices"
	"time"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/worksite"
)

var (
	// ErrNotFound is returned when the execution does not exist for the user, or the session belongs
	// to none.
	ErrNotFound = errors.New("EXECUTION_NOT_FOUND")
	// ErrRunning is returned for an execution of a task that already has one that did not end.
	ErrRunning = errors.New("EXECUTION_RUNNING")
	// ErrNotRunning is returned for a pause or a resume of a task without an execution under way.
	ErrNotRunning = errors.New("EXECUTION_NOT_RUNNING")
	// ErrNothingToExecute is returned for the execution of a task without a sub-task to do that can
	// start, or whose sub-tasks hold sub-tasks.
	ErrNothingToExecute = errors.New("NOTHING_TO_EXECUTE")
	// ErrNoFolder is returned for the execution of a task no folder is known for: an agent works in
	// one.
	ErrNoFolder = errors.New("TASK_WITHOUT_FOLDER")
)

// RefusedError is what an agent of an execution asked for and may not have now, in words it can act
// on.
type RefusedError struct{ Why string }

func (e RefusedError) Error() string { return "EXECUTION_REFUSED: " + e.Why }

// Execution is one execution of the sub-tasks of a task, with everything it knows.
type Execution struct {
	ID, TaskID string
	Mode       hubloov1.TaskExecutionMode
	State      hubloov1.TaskExecutionState
	// SessionID is the driver: the orchestrator, or the one chat. Empty until it is opened.
	SessionID string
	// Briefed tells that the driver was given its first message.
	Briefed bool
	// Blocked is why the driver cannot go on.
	Blocked Cause
	// Archived tells that the sessions of the execution were archived once its task was finished.
	Archived   bool
	CreateTime time.Time
	// Sites are where its agents work, one per project, the first that of the driver.
	Sites []Site
	// Parts are the sub-tasks it took in, in the order it did.
	Parts []*Part
	// Reviews are those of the pull requests of the task.
	Reviews []*Review
}

// Site is where the agents of an execution work in one project.
type Site struct {
	// Project tells it from another: the remote of its repository, else its path.
	Project string
	// Folder is the folder of the user the project is known by.
	Folder string
	// Worksite is the site whose branch is that of the task; without a provider, the agents work in
	// the folder itself.
	Worksite worksite.Site
}

// Shared tells whether the agents work in the folder of the site together, without a branch each.
func (s Site) Shared() bool { return s.Worksite.Provider == "" }

// PartState is where a sub-task stands in an execution.
type PartState int

const (
	// PartWaiting is a sub-task that starts once nothing it waits for is left.
	PartWaiting PartState = iota + 1
	// PartHeld is a sub-task put back to do by hand: it starts at the next resume or launch.
	PartHeld
	// PartStarted is a sub-task an agent does.
	PartStarted
	// PartFinished is a sub-task done, whose work is still to be gathered.
	PartFinished
	// PartMerged is a sub-task whose work is where it belongs.
	PartMerged
)

// Cause is why an agent cannot go on.
type Cause int

const (
	// CauseNone is an agent that goes on.
	CauseNone Cause = iota
	// CauseAsked is an agent that asked a question: the next message of the user answers.
	CauseAsked
	// CausePermission is an agent that waits for the user to allow a tool or to answer a card.
	CausePermission
	// CauseFailed is an agent that failed.
	CauseFailed
	// CauseIdle is an agent whose turn ended without a word on where the work stands.
	CauseIdle
	// CauseUnproven is an execution with everything done and a criterion of the task without proof.
	CauseUnproven
	// CauseStopped is an agent whose sub-task the user blocked: it asks nothing, and the next message of
	// the user has it go on.
	CauseStopped
)

// Fact is what the driver of an execution was told of a sub-task.
type Fact int

const (
	// FactNone is a sub-task the driver was told nothing of.
	FactNone Fact = iota
	// FactReady is a sub-task that can start.
	FactReady
	// FactStarted is a sub-task whose agent works.
	FactStarted
	// FactBlocked is a sub-task whose agent waits for the user.
	FactBlocked
	// FactFailed is a sub-task whose agent failed.
	FactFailed
	// FactFinished is a sub-task whose work is to be gathered.
	FactFinished
	// FactHeld is a sub-task the user stopped.
	FactHeld
	// FactMerged is a sub-task whose work is where it belongs.
	FactMerged
)

// Part is a sub-task an execution took in.
type Part struct {
	TaskID string
	State  PartState
	// SessionID is the session that does it, or did before it was held.
	SessionID string
	// Note is what the orchestrator adds to the first message of its agent.
	Note string
	// Told is what the driver knows of it.
	Told Fact
	// Blocked is why its agent cannot go on.
	Blocked Cause
}

// ReviewState is where the review of a pull request stands.
type ReviewState int

const (
	// ReviewNone is a pull request nobody reviews, or that changed since.
	ReviewNone ReviewState = iota
	// ReviewAsked is a pull request a reviewer reads.
	ReviewAsked
	// ReviewChanges is a pull request whose reviewer asked for changes.
	ReviewChanges
	// ReviewApproved is a pull request its reviewer found good.
	ReviewApproved
	// ReviewHeld is a pull request whose review was asked for during a pause: it starts at the resume.
	ReviewHeld
)

// Review is the review of a pull request of the task.
type Review struct {
	URL string
	// Repository is the repository of the pull request, as owner/name.
	Repository string
	// SessionID is the session that reviews it, kept from one reading to the next.
	SessionID string
	State     ReviewState
	// Merged tells that the pull request was merged.
	Merged bool
	// Blocked is why its reviewer cannot go on.
	Blocked Cause
}

// Message is a message to a session of a task.
type Message struct {
	ID string
	// TaskID is the task whose execution it is of.
	TaskID string
	// From is the session whose agent wrote it, empty for the service, and FromName the name the
	// conversation shows.
	From, FromName string
	// To is the session it is for.
	To   string
	Text string
	// Waits keeps it until the user writes to the session.
	Waits bool
	// Delivered tells that the agent was given it.
	Delivered  bool
	CreateTime time.Time
}

// Repository stores the executions and the messages of the tasks. Every call is scoped to a user:
// what another user holds does not exist. The executions and the messages of a task go with it.
type Repository interface {
	// Create stores a new execution and sets its identifier and its time in e. It fails with
	// task.ErrNotFound, or ErrRunning while the task has one that did not end.
	Create(ctx context.Context, userID string, e *Execution) error
	// OfTask returns the executions of a task, the latest first.
	OfTask(ctx context.Context, userID, taskID string) ([]*Execution, error)
	// OfSession returns the latest execution a session drives, or does or reviews a part of, or
	// ErrNotFound.
	OfSession(ctx context.Context, userID, sessionID string) (*Execution, error)
	// Open returns the executions that did not end, the oldest first.
	Open(ctx context.Context, userID string) ([]*Execution, error)
	// Unarchived returns the executions that ended, are not archived and whose task is done, the
	// oldest first.
	Unarchived(ctx context.Context, userID string) ([]*Execution, error)
	// Latest returns the latest execution of each task of a space that had one, by task, as the app
	// shows it.
	Latest(ctx context.Context, userID, spaceID string) (map[string]*hubloov1.TaskExecution, error)
	// Save writes everything of an execution but its task, its mode and its time, or fails with
	// ErrNotFound. A part whose sub-task is gone is left out.
	Save(ctx context.Context, userID string, e *Execution) error
	// Delete forgets an execution, or fails with ErrNotFound.
	Delete(ctx context.Context, userID, executionID string) error
	// AddMessage stores a message and sets its identifier and its time in m, or fails with
	// task.ErrNotFound.
	AddMessage(ctx context.Context, userID string, m *Message) error
	// SaveMessage writes whether a message waits and whether it was delivered; one that is gone is no
	// error.
	SaveMessage(ctx context.Context, userID string, m Message) error
	// DropMessage forgets a message; one that is gone is no error.
	DropMessage(ctx context.Context, userID, messageID string) error
	// Messages returns the messages of a task, the oldest first.
	Messages(ctx context.Context, userID, taskID string) ([]Message, error)
	// Undelivered returns the messages of the user no agent was given yet, the oldest first.
	Undelivered(ctx context.Context, userID string) ([]Message, error)
}

// Part returns the part of a sub-task; nil for one the execution did not take in.
func (e *Execution) Part(taskID string) *Part {
	for _, p := range e.Parts {
		if p.TaskID == taskID {
			return p
		}
	}
	return nil
}

// Review returns the review of a pull request; nil for one the execution does not know.
func (e *Execution) Review(url string) *Review {
	for _, r := range e.Reviews {
		if r.URL == url {
			return r
		}
	}
	return nil
}

// Site returns where the agents work in a project, and whether the execution knows it.
func (e *Execution) Site(project string) (Site, bool) {
	for _, s := range e.Sites {
		if s.Project == project {
			return s, true
		}
	}
	return Site{}, false
}

// Clone returns a copy of the execution that shares nothing with it.
func (e *Execution) Clone() *Execution {
	out := *e
	out.Sites = slices.Clone(e.Sites)
	out.Parts, out.Reviews = slices.Clone(e.Parts), slices.Clone(e.Reviews)
	for i, p := range out.Parts {
		copied := *p
		out.Parts[i] = &copied
	}
	for i, r := range out.Reviews {
		copied := *r
		out.Reviews[i] = &copied
	}
	return &out
}

// Merged tells whether the pull request of a repository is merged: the last the execution knows, whose
// branch the ones before it left.
func (e *Execution) Merged(repository string) bool {
	merged := false
	for _, r := range e.Reviews {
		if r.Repository == repository {
			merged = r.Merged
		}
	}
	return merged
}

// Sessions returns the sessions of the execution, each once: the driver, those that do its sub-tasks
// and its reviewers.
func (e *Execution) Sessions() []string {
	var ids []string
	seen := map[string]bool{"": true}
	add := func(sessionID string) {
		if !seen[sessionID] {
			seen[sessionID] = true
			ids = append(ids, sessionID)
		}
	}
	add(e.SessionID)
	for _, p := range e.Parts {
		add(p.SessionID)
	}
	for _, r := range e.Reviews {
		add(r.SessionID)
	}
	return ids
}

// Project returns what tells the project of a folder from another: the remote of its repository, else
// its path.
func Project(f *hubloov1.TaskFolder) string {
	if f.GetRemote() != "" {
		return f.GetRemote()
	}
	return f.GetPath()
}

// FolderOf returns the folder a sub-task is about: its own, else the first of its parent; nil for none.
func FolderOf(it, sub *hubloov1.Task) *hubloov1.TaskFolder {
	if len(sub.GetFolders()) > 0 {
		return sub.GetFolders()[0]
	}
	if len(it.GetFolders()) > 0 {
		return it.GetFolders()[0]
	}
	return nil
}

// Folders returns the first folder of each project of a task, its own before those of its sub-tasks.
func Folders(it *hubloov1.Task, subtasks []*hubloov1.Task) []*hubloov1.TaskFolder {
	var folders []*hubloov1.TaskFolder
	seen := map[string]bool{}
	for _, of := range append([]*hubloov1.Task{it}, subtasks...) {
		for _, f := range of.GetFolders() {
			if !seen[Project(f)] {
				seen[Project(f)] = true
				folders = append(folders, f)
			}
		}
	}
	return folders
}
