package inspector

import (
	"context"
	"path/filepath"
	"strings"
	"time"

	"github.com/hubloo/hubloo/internal/connector"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/worksite"
)

// snapshot is what the modules of a session read for one run, copied out of the session so that
// they compute without its lock. It is every source of module.Input.
type snapshot struct {
	now        time.Time
	usage      executor.Usage
	model      string
	limits     []executor.Limit
	agents     []module.Agent
	tasks      []executor.Task
	background []module.BackgroundTask
	git        *hubloov1.GitState
	project    *hubloov1.Project
	pr         *connector.PullRequest
	summary    connector.CheckSummary
	worksite   *hubloov1.Worksite
	// activity is what runs in the worksite while it is watched.
	activity worksite.SiteActivity
	// discard lets the worksite go with the work it kept.
	discard func(ctx context.Context) error
}

// limitNames are the names the inspector gives the limits Claude Code reports; another limit
// keeps the name of its kind.
var limitNames = map[string]string{
	"five_hour":                  "Session",
	"seven_day":                  "Semaine",
	"seven_day_opus":             "Semaine · Opus",
	"seven_day_sonnet":           "Semaine · Sonnet",
	"seven_day_overage_included": "Semaine · dépassement",
	"overage":                    "Dépassement",
}

// limitLevels are the levels of the limits the agent reports; a limit it says nothing of is plain.
var limitLevels = map[executor.LimitStatus]module.LimitLevel{
	executor.LimitWarning: module.LimitNear,
	executor.LimitReached: module.LimitReached,
}

// Usage returns the context; a window the agent did not say is guessed from the name of the
// model.
func (s *snapshot) Usage(context.Context, string) (module.Usage, error) {
	window := s.usage.ContextWindow
	if window <= 0 {
		window = contextWindow(s.model)
	}
	return module.Usage{
		ContextFraction: float64(s.usage.ContextTokens) / float64(window),
	}, nil
}

// contextWindow guesses the context window of a model from its name: a million tokens for the
// models named with [1m], else 200 000.
func contextWindow(model string) int64 {
	if strings.Contains(strings.ToLower(model), "[1m]") {
		return millionWindow
	}
	return 200_000
}

// millionWindow is the largest context window of the models, in tokens.
const millionWindow = 1_000_000

// Limits returns the limits, with the soonest reset still to come.
func (s *snapshot) Limits(context.Context, string) (module.Limits, error) {
	var limits module.Limits
	for _, l := range s.limits {
		name := limitNames[l.Kind]
		if name == "" {
			name = l.Kind
		}
		limit := module.Limit{Name: name, Fraction: l.Fraction, Level: limitLevels[l.Status]}
		if !l.Reset.IsZero() && !l.Reset.After(s.now) {
			// The window has reset since the agent said where the limit stood.
			limit.Level = module.LimitNormal
		}
		limits.Items = append(limits.Items, limit)
		if l.Reset.After(s.now) && (limits.Reset.IsZero() || l.Reset.Before(limits.Reset)) {
			limits.Reset = l.Reset
		}
	}
	return limits, nil
}

func (s *snapshot) Agents(context.Context, string) ([]module.Agent, error) {
	return s.agents, nil
}

func (s *snapshot) BackgroundTasks(context.Context, string) ([]module.BackgroundTask, error) {
	return s.background, nil
}

// taskStatuses are the statuses of the tasks of the agent as the modules name them.
var taskStatuses = map[string]module.TaskStatus{
	"pending":     module.TaskPending,
	"in_progress": module.TaskActive,
	"completed":   module.TaskDone,
}

// Tasks returns the tasks, each named by what the agent does while it is in progress.
func (s *snapshot) Tasks(context.Context, string) ([]module.Task, error) {
	tasks := make([]module.Task, 0, len(s.tasks))
	for _, t := range s.tasks {
		status := taskStatuses[t.Status]
		text := t.Subject
		if status == module.TaskActive && t.ActiveForm != "" {
			text = t.ActiveForm
		}
		tasks = append(tasks, module.Task{Text: text, Status: status})
	}
	return tasks, nil
}

// Git returns the git state; the folder of the project is its name, else the top of the working
// tree.
func (s *snapshot) Git(context.Context, string) (module.GitState, error) {
	g := s.git
	if !g.GetIsRepo() {
		return module.GitState{}, nil
	}
	state := module.GitState{
		Branch: g.GetBranch(), Ahead: int(g.GetAhead()), Worktree: g.GetWorktree(),
		ProjectFolder: s.project.GetName(), Added: int(g.GetAdded()), Removed: int(g.GetRemoved()),
		CommitCount: int(g.GetCommitCount()), CommitCountTruncated: g.GetCommitCountTruncated(),
	}
	if state.ProjectFolder == "" {
		state.ProjectFolder = filepath.Base(g.GetRoot())
	}
	for _, c := range g.GetCommits() {
		state.Commits = append(state.Commits, module.Commit{
			Hash: c.GetSha(), Subject: c.GetSubject(), Time: c.GetTime().AsTime(),
		})
	}
	return state, nil
}

var pullRequestStates = map[connector.PullRequestState]module.PullRequestState{
	connector.PullRequestOpen:   module.PullRequestOpen,
	connector.PullRequestMerged: module.PullRequestMerged,
	connector.PullRequestClosed: module.PullRequestClosed,
}

func (s *snapshot) PullRequest(context.Context, string) (*module.PullRequest, error) {
	if s.pr == nil {
		return nil, nil
	}
	state := pullRequestStates[s.pr.State]
	if state == module.PullRequestOpen && s.pr.Draft {
		state = module.PullRequestDraft
	}
	return &module.PullRequest{Number: s.pr.Number, Title: s.pr.Title, URL: s.pr.URL, State: state}, nil
}

var checkStatuses = map[connector.CheckStatus]module.CheckStatus{
	connector.CheckQueued:    module.CheckPending,
	connector.CheckRunning:   module.CheckRunning,
	connector.CheckSuccess:   module.CheckSucceeded,
	connector.CheckFailure:   module.CheckFailed,
	connector.CheckCancelled: module.CheckCancelled,
	connector.CheckSkipped:   module.CheckSkipped,
}

func (s *snapshot) Checks(context.Context, string) (module.Checks, error) {
	checks := module.Checks{Provider: s.summary.Provider}
	for _, c := range s.summary.Checks {
		checks.Items = append(checks.Items, module.Check{
			Name: c.Name, Status: checkStatuses[c.Status], Duration: c.Duration, URL: c.URL,
		})
	}
	return checks, nil
}

// keptReasons are the reasons a session keeps for a worksite kept, as the modules name them.
var keptReasons = map[string]module.WorksiteKept{
	worksite.ErrUnpushedWork.Error():    module.WorksiteUnpushedWork,
	worksite.ErrUncommittedWork.Error(): module.WorksiteUncommittedWork,
}

// Worksite returns the worksite of the session with what runs there; the zero Worksite for its
// folder.
func (s *snapshot) Worksite(context.Context, string) (module.Worksite, error) {
	w := s.worksite
	if w == nil {
		return module.Worksite{}, nil
	}
	out := module.Worksite{
		Provider: w.GetProvider(), Name: w.GetName(), Branch: w.GetBranch(), Kept: keptReasons[w.GetKept()],
		Released: w.GetReleased(),
	}
	for _, r := range s.activity.Runs {
		out.Runs = append(out.Runs, module.WorksiteRun{Command: r.Command, Waiting: r.Waiting, Place: r.Place, Since: r.Since})
	}
	return out, nil
}

// Discard lets the worksite of the session go with the work it kept.
func (s *snapshot) Discard(ctx context.Context, _ string) error {
	return s.discard(ctx)
}
