package colony

import (
	"context"
	"errors"
	"time"
)

// The errors of the service of Colony, which a Service maps the stable codes of Colony to.
var (
	// ErrIncompatibleAPI is returned by a service of Colony that serves no API this client speaks.
	ErrIncompatibleAPI = errors.New("COLONY_INCOMPATIBLE")
	// ErrUnreachable is returned when the service of Colony does not answer and cannot be started.
	ErrUnreachable = errors.New("COLONY_UNREACHABLE")
	// ErrNoColonyFile is returned when the default branch of the origin of a repository has no
	// colony.yaml: Colony makes no environment of it.
	ErrNoColonyFile = errors.New("NO_COLONY_FILE")
	// ErrEnvironmentNotFound is returned for an environment Colony does not have.
	ErrEnvironmentNotFound = errors.New("ENVIRONMENT_NOT_FOUND")
	// ErrBranchNotFound is returned for a branch neither the origin nor the clone of Colony holds.
	ErrBranchNotFound = errors.New("BRANCH_NOT_FOUND")
	// ErrUnpushedWork is returned by RemoveEnvironment for an environment whose branch holds
	// commits the origin lacks: it is kept.
	ErrUnpushedWork = errors.New("UNPUSHED_WORK")
	// ErrUncommittedWork is returned by RemoveEnvironment for an environment holding changes not
	// committed, or whose state cannot be read: it is kept.
	ErrUncommittedWork = errors.New("UNCOMMITTED_WORK")
	// ErrDropped ends the events of a subscriber that did not read them as fast as they came: it
	// missed those after the last it read, and subscribes again.
	ErrDropped = errors.New("COLONY_EVENTS_DROPPED")
)

// Connect returns the Service of the colony executable at program, which starts the service of
// Colony, with environ, when nothing answers. It reaches nothing yet.
type Connect func(program string, environ []string) (Service, error)

// Version is the version of a service of Colony.
type Version struct {
	// Version is the version of Colony the service runs.
	Version string
	// APIs are the versions of the API it serves, such as v1.
	APIs []string
	// Environments tells whether it gives environments through this client: a version of Colony
	// that serves only its version and its events gives none.
	Environments bool
}

// Environment is an environment of Colony: the worktree of a repository it keeps for an agent.
type Environment struct {
	// Name is its name, unique on the root of Colony.
	Name string
	// Repository is its repository, as owner/name.
	Repository string
	// Branch is the branch its worktree is on.
	Branch string
	// Path is the folder of its worktree.
	Path string
}

// NewEnvironment asks for an environment.
type NewEnvironment struct {
	// Name is its name.
	Name string
	// Repository is its repository, as owner/name.
	Repository string
	// Branch is the branch its worktree works on.
	Branch string
	// Existing tells that Branch exists already, on the origin or in the clone of Colony: the
	// worktree takes it as it is, ErrBranchNotFound when it is gone. Otherwise Branch is made.
	Existing bool
	// FromEnvironment is the environment whose last commit a new branch starts from,
	// ErrEnvironmentNotFound when it is gone.
	FromEnvironment string
	// FromBranch is the branch a new branch starts from when FromEnvironment is empty,
	// ErrBranchNotFound when it is gone. With neither, a new branch starts from the default branch
	// of the origin.
	FromBranch string
}

// Service is what the provider asks of the service of Colony, in the vocabulary of Hubloo: the
// public client of Colony stands behind it.
type Service interface {
	// Version returns the version of the service, starting it when nothing answers;
	// ErrIncompatibleAPI when it serves no API this client speaks, ErrUnreachable when it does not
	// answer.
	Version(ctx context.Context) (Version, error)
	// AddRepository makes Colony know the repository whose origin is url, cloning it from there
	// the first time, which takes as long as the clone, and returns it as owner/name.
	AddRepository(ctx context.Context, url string) (string, error)
	// CreateEnvironment creates an environment; ErrNoColonyFile when the default branch of the
	// origin of its repository has no colony.yaml.
	CreateEnvironment(ctx context.Context, env NewEnvironment) (Environment, error)
	// Environment returns an environment; ErrEnvironmentNotFound when Colony does not have it.
	Environment(ctx context.Context, name string) (Environment, error)
	// RemoveEnvironment removes an environment and stops what it runs; ErrUnpushedWork or
	// ErrUncommittedWork when it holds work that is not pushed or not committed, unless discard.
	// An environment already gone is ErrEnvironmentNotFound.
	RemoveEnvironment(ctx context.Context, name string, discard bool) error
	// Close lets go of the connections kept open between two requests, once the provider no longer
	// uses this Service; a call under way still ends.
	Close()
	// Events subscribes to what the service tells of the runs of its environments, starting the
	// service when nothing answers, and returns once the service listens: every event from then on
	// reaches the stream, never one before. The stream lasts until ctx ends or it is closed.
	Events(ctx context.Context) (EventStream, error)
}

// EventStream is a subscription to the events of the service of Colony.
type EventStream interface {
	// Started is when the service started: a service started again has lost the runs of the one
	// before.
	Started() time.Time
	// Next returns the next event, waiting for it. Once the stream ended, it returns an error:
	// ErrDropped when the subscriber fell behind, ErrUnreachable when the service went away, or the
	// error of the context.
	Next() (Event, error)
	// Close ends the subscription.
	Close() error
}

// EventKind is what an event of Colony tells.
type EventKind int

// The kinds of the events of Colony the activity reads; the others are not given.
const (
	// EventRunStarted tells that Run started.
	EventRunStarted EventKind = iota + 1
	// EventRunEnded tells that Run ended.
	EventRunEnded
	// EventQueue tells the whole queue of the machine after it changed: Running and Waiting.
	EventQueue
)

// Event is something the service of Colony tells of the runs of its environments.
type Event struct {
	// Time is when it happened.
	Time time.Time
	Kind EventKind
	// Run is the run that started or ended.
	Run Run
	// Running are the runs that run, in the order they started, and Waiting those that wait, in
	// the order they will start: the whole queue, for EventQueue.
	Running, Waiting []Run
}

// Run is a command an environment runs through the queue of the machine.
type Run struct {
	// ID identifies the run for the life of the service.
	ID string
	// Environment is the name of the environment the run belongs to.
	Environment string
	// Command is the command, as the colony.yaml of the repository names it, such as test.
	Command string
}
