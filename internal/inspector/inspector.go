// Package inspector feeds the modules of the inspector of each session: what its agent reports
// (the context, the limits, the sub-agents, the tasks), the git state of its folder, the pull
// request and the checks of its branch, and its worksite with what runs there. Each change runs the modules of the session and journals
// the states that changed as durable events, then publishes them to the live clients.
package inspector

import (
	"context"
	"errors"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/connector"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/worksite"
)

// Module provides the Inspector, closed when the process stops.
var Module = fx.Module("inspector", fx.Provide(func(
	lc fx.Lifecycle, runner module.Runner, tracker project.Tracker, poller connector.Poller,
	activity worksite.Activity, connectors connector.Registry, projects project.ProjectRepository,
	limits LimitRepository, conversations history.Source, cfg config.Config, s store.Store, b bus.Bus,
	log zerolog.Logger,
) Inspector {
	i := NewInspector(runner, tracker, poller, activity, connectors, projects, limits,
		NewAccounts(cfg.HomeDir, cfg.ClaudeConfigDir), conversations, s, b, log)
	lc.Append(fx.StopHook(i.Close))
	return i
}))

// ErrClosed is returned when a closed Inspector is asked to follow a session.
var ErrClosed = errors.New("INSPECTOR_CLOSED")

// Inspector follows the sessions whose inspector the app may show, and keeps their modules up to
// date. Every call names its session, which the caller has checked belongs to the user.
type Inspector interface {
	// Follow starts following a session: the git state of its folder, or of its worksite while it
	// holds one, then the pull request and the checks of its branch once its repository has a
	// connector and its settings a credential for it, and its worksite with what runs there, while
	// the activity of its provider is watched for a worksite it holds. Following it again takes its
	// worksite as it is now, and runs its modules again when it changed, but never moves the folder
	// of its git state: the folder moves only with the CwdChanged of its agent. The folder is not
	// kept, so after a restart an idle session that had moved into a worktree is followed in the
	// folder it started in until its agent starts again and says where it works. It fails when the
	// folder cannot be watched; what the agent reports is followed all the same.
	Follow(ctx context.Context, userID string, s *hubloov1.Session) error
	// Unfollow stops following a session, once it is archived or deleted, and what runs in its
	// worksite: no state of the session is journaled once it returns, those of a refresh under way
	// being journaled first.
	Unfollow(sessionID string)
	// Apply feeds what the agent of a followed session produced: its reports for the modules, the
	// folder it moves to, the commands that may change its git state or its pull request.
	Apply(ctx context.Context, userID, sessionID string, update executor.Update)
	// PullRequest returns the pull request of the branch of a followed session as its git state
	// carries it; nil without one, or for a session not followed.
	PullRequest(sessionID string) *hubloov1.PullRequest
	// WorksBehind tells whether the agent of a followed session has work of its own under way in the
	// background, which goes on once its turn ends: a command, a monitor, a sub-agent.
	WorksBehind(sessionID string) bool
	// View tells whether the app shows a session, which quickens the refresh of its pull request
	// while its checks run. Shown, its modules are brought up to date in the background: the
	// context its last turn left read back from its conversation once, and the limits of the
	// account as they stand. A session shown before it is followed is brought up to date once it
	// is.
	View(sessionID string, viewed bool)
	// Action runs an action of a module of a session: module.ErrModuleNotFound for a module not
	// active for it, module.ErrActionNotFound for an action the module does not offer.
	Action(ctx context.Context, userID, sessionID, moduleID, actionID string) error
	// OnMerged calls fn, on a goroutine of its own, when the pull request of a followed session
	// whose settings archive it on merge is seen going from open to merged, once its agent does not
	// work: archiving stops the agent. A branch left while its pull request was open, as after gh
	// pr merge --delete-branch, has its pull request read one last time.
	OnMerged(fn func(userID, sessionID string))
	// OnDiscard calls fn when the user discards, from the block of its worksite, the worksite a
	// followed session let go but kept for the work it holds: fn lets it go with that work. The
	// error of fn is the error of the action.
	OnDiscard(fn func(ctx context.Context, userID, sessionID string) error)
	// Close stops following every session and waits for the updates being taken and the calls of
	// OnMerged under way.
	Close()
}

// NewInspector returns the Inspector that runs the modules with runner, follows the git states
// with tracker, the pull requests with poller, through the connectors of their repositories, and
// what runs in the worksites of the provider of activity with activity, keeps the limits of each
// account, as accounts names them, in limits, reads the context of a session that never ended a
// turn in the service from its conversation in conversations, and journals the states in s before
// publishing them on b.
func NewInspector(
	runner module.Runner, tracker project.Tracker, poller connector.Poller, activity worksite.Activity,
	connectors connector.Registry, projects project.ProjectRepository, limits LimitRepository, accounts Accounts,
	conversations history.Source, s store.Store, b bus.Bus, log zerolog.Logger,
) Inspector {
	return NewInspectorWithClock(
		runner, tracker, poller, activity, connectors, projects, limits, accounts, conversations, s, b, log, time.Now)
}

// NewInspectorWithClock is NewInspector telling the time with now.
func NewInspectorWithClock(
	runner module.Runner, tracker project.Tracker, poller connector.Poller, activity worksite.Activity,
	connectors connector.Registry, projects project.ProjectRepository, limits LimitRepository, accounts Accounts,
	conversations history.Source, s store.Store, b bus.Bus, log zerolog.Logger, now func() time.Time,
) Inspector {
	ctx, cancel := context.WithCancel(context.Background())
	i := &inspector{
		ctx: ctx, cancel: cancel,
		runner: runner, tracker: tracker, poller: poller, activity: activity, connectors: connectors, projects: projects,
		limitRepo: limits, accounts: accounts, conversations: conversations, store: s, bus: b, log: log.With().Str("component", "inspector").Logger(), now: now,
		sessions: map[string]*followed{}, watchers: map[connector.Target]map[string]bool{},
		targets: map[string]connector.Target{}, last: map[connector.Target]connector.Update{},
		viewed: map[string]bool{}, limits: map[accountKey]*account{},
	}
	i.unsubscribe = []func(){
		tracker.Subscribe(i.gitChanged), poller.Subscribe(i.pullChanged), activity.Subscribe(i.activityChanged),
	}
	return i
}
