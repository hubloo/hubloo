package module

import (
	"context"
	"time"
)

// The sources a block reads. Each is small so the brick that owns the data implements it without
// knowing the modules: the executor, the git repository, the connectors.

// UsageReader reads how much of its context window a session uses.
type UsageReader interface {
	// Usage returns the usage of the session.
	Usage(ctx context.Context, sessionID string) (Usage, error)
}

// Usage is the context window a session fills.
type Usage struct {
	// ContextFraction is the share of the context window used, from 0 to 1.
	ContextFraction float64
}

// LimitReader reads the limits of the subscription a session runs on.
type LimitReader interface {
	// Limits returns the limits; none without a subscription.
	Limits(ctx context.Context, sessionID string) (Limits, error)
}

// Limits are the limits of a subscription, as the executor names them.
type Limits struct {
	// Reset is when the next limit resets; zero when unknown.
	Reset time.Time
	Items []Limit
}

// Limit is one limit, such as the week or a model.
type Limit struct {
	Name string
	// Fraction is the share used, from 0 to 1.
	Fraction float64
	Level    LimitLevel
}

// LimitLevel is how close a limit is to stopping the agent, as the executor says it.
type LimitLevel int

// The levels of a limit. The zero value is the plain one, which a source that knows nothing more
// gives.
const (
	LimitNormal LimitLevel = iota
	// LimitNear: the agent runs, close to the limit.
	LimitNear
	// LimitReached: the agent may not run until the limit resets.
	LimitReached
)

// AgentReader reads the sub-agents of a session.
type AgentReader interface {
	// Agents returns the sub-agents of the session, in the order they started.
	Agents(ctx context.Context, sessionID string) ([]Agent, error)
}

// AgentStatus is where a sub-agent stands.
type AgentStatus int

// The states of a sub-agent. The zero value is unknown, so a source that forgets to set it shows
// nothing rather than a false state.
const (
	AgentUnknown AgentStatus = iota
	AgentRunning
	AgentSucceeded
	AgentFailed
)

// Agent is a sub-agent of a session.
type Agent struct {
	Name   string
	Status AgentStatus
	// Started is when it started; zero when unknown.
	Started time.Time
	// Duration is how long it ran, or has been running.
	Duration time.Duration
}

// TaskReader reads the tasks the agent of a session keeps.
type TaskReader interface {
	// Tasks returns the tasks in their order.
	Tasks(ctx context.Context, sessionID string) ([]Task, error)
}

// TaskStatus is where a task stands.
type TaskStatus int

// The states of a task; the zero value is unknown.
const (
	TaskUnknown TaskStatus = iota
	TaskPending
	TaskActive
	TaskDone
)

// Task is a task of the agent.
type Task struct {
	Text   string
	Status TaskStatus
}

// BackgroundTaskReader reads the tasks the agent of a session runs in the background.
type BackgroundTaskReader interface {
	// BackgroundTasks returns the tasks, in the order they started.
	BackgroundTasks(ctx context.Context, sessionID string) ([]BackgroundTask, error)
}

// BackgroundTaskStatus is where a background task stands.
type BackgroundTaskStatus int

// The states of a background task. The zero value is unknown, so a source that forgets to set it
// shows nothing rather than a false state.
const (
	BackgroundTaskUnknown BackgroundTaskStatus = iota
	BackgroundTaskRunning
	BackgroundTaskSucceeded
	BackgroundTaskFailed
	// BackgroundTaskStopped: stopped before it ended.
	BackgroundTaskStopped
)

// BackgroundTask is a task the agent runs in the background, such as a command it left running.
type BackgroundTask struct {
	// Command is what the task runs: a command line when Shell, else what the agent said of it.
	Command string
	Shell   bool
	Status  BackgroundTaskStatus
	// Started is when it started; zero when unknown.
	Started time.Time
	// Duration is how long it ran, or has been running.
	Duration time.Duration
}

// GitReader reads the state of the repository a session works in.
type GitReader interface {
	// Git returns the state of the repository.
	Git(ctx context.Context, sessionID string) (GitState, error)
}

// GitState is the repository of a session as the inspector shows it.
type GitState struct {
	Branch string
	// Ahead is the number of commits not pushed.
	Ahead int
	// Worktree is the name of the worktree the session works in, empty outside one.
	Worktree string
	// ProjectFolder is the name of the folder of the project.
	ProjectFolder string
	// Added and Removed are the uncommitted lines, new files included.
	Added   int
	Removed int
	// Commits are the newest commits of the branch, the most recent first.
	Commits []Commit
	// CommitCount is how many commits the branch has, Commits holding only the newest.
	CommitCount int
	// CommitCountTruncated tells that the branch has more commits than CommitCount, a lower bound.
	CommitCountTruncated bool
}

// Commit is a commit of the branch.
type Commit struct {
	Hash    string
	Subject string
	Time    time.Time
}

// PullRequestReader reads the pull request of the branch of a session.
type PullRequestReader interface {
	// PullRequest returns the pull request of the branch, nil when there is none.
	PullRequest(ctx context.Context, sessionID string) (*PullRequest, error)
}

// PullRequestState is where a pull request stands.
type PullRequestState int

// The states of a pull request; the zero value is unknown.
const (
	PullRequestUnknown PullRequestState = iota
	PullRequestOpen
	PullRequestDraft
	PullRequestMerged
	PullRequestClosed
)

// PullRequest is the pull request of a branch.
type PullRequest struct {
	Number int
	Title  string
	State  PullRequestState
	URL    string
}

// CheckReader reads the checks of the branch of a session.
type CheckReader interface {
	// Checks returns the checks of the last commit of the branch.
	Checks(ctx context.Context, sessionID string) (Checks, error)
}

// Checks are the checks of a commit, from one provider.
type Checks struct {
	// Provider is the name of the provider, such as GitHub Actions.
	Provider string
	// URL is the page of every check of the commit at the provider; empty when it has none.
	URL   string
	Items []Check
}

// CheckStatus is where a check stands.
type CheckStatus int

// The states of a check; the zero value is unknown.
const (
	CheckUnknown CheckStatus = iota
	CheckPending
	CheckRunning
	CheckSucceeded
	CheckFailed
	CheckCancelled
	CheckSkipped
)

// Check is one check of a commit.
type Check struct {
	Name   string
	Status CheckStatus
	// Duration is how long it ran, or has been running.
	Duration time.Duration
	URL      string
}

// WorksiteSource reads the worksite a session works in, and discards what it keeps.
type WorksiteSource interface {
	// Worksite returns the worksite of the session.
	Worksite(ctx context.Context, sessionID string) (Worksite, error)
	// Discard lets the worksite of the session go with the work it kept, which is lost.
	Discard(ctx context.Context, sessionID string) error
}

// WorksiteKept is why a worksite was kept when its session let it go.
type WorksiteKept int

// The reasons a worksite is kept. The zero value is a worksite not kept.
const (
	WorksiteNotKept WorksiteKept = iota
	// WorksiteUnpushedWork: its branch holds commits not pushed.
	WorksiteUnpushedWork
	// WorksiteUncommittedWork: it holds changes not committed.
	WorksiteUncommittedWork
)

// Worksite is the worksite of a session as the inspector shows it: where its agent works, and what
// runs there.
type Worksite struct {
	// Provider names the provider that gave it, such as colony.
	Provider string
	// Name is its name with its provider, such as the name of an environment of Colony.
	Name   string
	Branch string
	// Kept is why the session let it go without it going; WorksiteNotKept otherwise.
	Kept WorksiteKept
	// Released tells that the session let it go.
	Released bool
	// Runs are the commands it runs, then those it waits to run, through what its provider shares
	// between the worksites of the machine.
	Runs []WorksiteRun
	// Processes are the processes it keeps running, such as servers.
	Processes []WorksiteProcess
	// Devices are the devices it holds, such as a simulator.
	Devices []WorksiteDevice
}

// WorksiteRun is a command a worksite runs, or waits to run.
type WorksiteRun struct {
	Command string
	// Waiting tells that it waits for its turn, Place being its place among every command that
	// waits on the machine, from 1.
	Waiting bool
	Place   int
	// Since is when it started running; zero while it waits, or when unknown.
	Since time.Time
}

// WorksiteProcess is a process a worksite keeps, such as a server.
type WorksiteProcess struct {
	Name    string
	Running bool
}

// WorksiteDevice is a device a worksite holds, such as a simulator.
type WorksiteDevice struct {
	Name string
}
