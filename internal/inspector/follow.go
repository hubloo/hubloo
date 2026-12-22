package inspector

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"slices"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/connector"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/worksite"
)

type inspector struct {
	runner     module.Runner
	tracker    project.Tracker
	poller     connector.Poller
	activity   worksite.Activity
	connectors connector.Registry
	projects   project.ProjectRepository
	limitRepo  LimitRepository
	// accounts names the account of each session.
	accounts Accounts
	// conversations holds the conversations the executor keeps, for the context of a session that
	// never ended a turn in the service.
	conversations history.Source
	store         store.Store
	bus           bus.Bus
	log           zerolog.Logger
	now           func() time.Time

	unsubscribe []func()
	// ctx ends the reads of the inspector when it closes.
	ctx    context.Context //nolint:containedctx // the life of the inspector, ended by Close
	cancel context.CancelFunc
	// callbacks counts the updates of the tracker and the poller being taken, and the last looks
	// at a pull request under way; merging counts the calls of OnMerged under way.
	callbacks sync.WaitGroup
	merging   sync.WaitGroup

	// mu guards the sessions and how their pull requests are watched; it is never taken under the
	// lock of a session.
	mu       sync.Mutex
	sessions map[string]*followed
	// watchers holds the sessions of each watched target: the poller watches a target once, for
	// every session on its branch.
	watchers map[connector.Target]map[string]bool
	// targets holds the target of each session whose pull request is watched.
	targets map[string]connector.Target
	// last holds the last update of each watched target, for a session that joins its watchers.
	last map[connector.Target]connector.Update
	// viewed holds the sessions the app shows, followed or not yet.
	viewed map[string]bool
	// limits holds the limits of each account of each user.
	limits map[accountKey]*account
	// putLimits serializes the writes of the limits, so that the last reported is the one kept.
	putLimits sync.Mutex
	merged    []func(userID, sessionID string)
	discards  []func(ctx context.Context, userID, sessionID string) error
	closed    bool
}

// followed is a followed session and what its modules read.
type followed struct {
	userID string
	id     string
	log    zerolog.Logger
	// credentials are those of the settings of the session, for the connectors; they never leave
	// the memory of the service.
	credentials    map[string]string
	archiveOnMerge bool
	// model is the model of the settings of the session, which tells its context window when the
	// agent does not.
	model string
	// account names the account the agent runs on, which its limits belong to; subscribed is false
	// for an agent sent to the API, which has no limits.
	account    string
	subscribed bool

	// run serializes the runs of the modules of the session and the journal of their states, so
	// that the states go out in the order of their versions.
	run sync.Mutex
	// journaling guards gone, and is held while the states of a refresh are journaled: Unfollow
	// takes it to mark the session gone, so no state of the session is journaled once it returns.
	journaling sync.Mutex
	gone       bool
	// sentGit is the git state last journaled, with its pull request; guarded by run.
	sentGit *hubloov1.GitState

	// cwd is the folder the git state is followed in, and watching the worksite whose activity is
	// watched, empty for none; both guarded by the mu of the inspector.
	cwd      string
	watching string

	// mu guards what follows.
	mu sync.Mutex
	reported
	git *hubloov1.GitState
	// project is the project of the git state, for its name and its remote.
	project *hubloov1.Project
	// pulls and checks tell whether the connector of the repository reads the pull request and
	// the checks of the branch, with a credential of the session.
	pulls, checks bool
	pr            *connector.PullRequest
	summary       connector.CheckSummary
	// working tells whether the agent is in its turn, which holds back an archive on merge until
	// the turn ends: archiving stops the agent. asking counts the questions it waits an answer for.
	working bool
	asking  int
	// merged tells that the merge of the pull request was seen, and archiveDue that its archive
	// waits for the turn to end.
	merged, archiveDue bool
	// worksite is the worksite of the session as Follow last gave it; nil for its folder.
	worksite *hubloov1.Worksite
}

func (i *inspector) Follow(ctx context.Context, userID string, s *hubloov1.Session) error {
	i.mu.Lock()
	if i.closed {
		i.mu.Unlock()
		return ErrClosed
	}
	if f := i.sessions[s.GetId()]; f != nil {
		i.mu.Unlock()
		i.again(ctx, f, s.GetWorksite())
		return nil
	}
	i.mu.Unlock()
	account, subscribed := i.accounts.Of(s.GetSettings())
	f := &followed{
		userID: userID, id: s.GetId(), log: i.log.With().Str("session_id", s.GetId()).Logger(),
		credentials:    maps.Clone(s.GetSettings().GetCredentials()),
		archiveOnMerge: s.GetSettings().GetArchiveOnMerge(),
		model:          s.GetSettings().GetModel(),
		account:        account, subscribed: subscribed,
		reported: newReported(),
	}
	i.loadLimits(ctx, f)
	i.mu.Lock()
	if i.closed || i.sessions[s.GetId()] != nil {
		closed, followed := i.closed, i.sessions[s.GetId()]
		i.mu.Unlock()
		if closed {
			return ErrClosed
		}
		i.again(ctx, followed, s.GetWorksite())
		return nil
	}
	i.sessions[s.GetId()] = f
	placed := i.place(f, s.GetWorksite())
	viewed := i.viewed[s.GetId()]
	i.mu.Unlock()
	if viewed {
		i.show(f)
	} else if placed {
		// Its worksite shows before the git state of its folder comes, which may never come.
		i.refresh(ctx, f, nil)
	}
	return i.move(ctx, f, folderOf(s))
}

// again takes the worksite of a session followed already, and runs its modules again when it
// changed. The folder of its git state stays where it is: the agent may have moved the session
// since, into a worktree, which CwdChanged says.
func (i *inspector) again(ctx context.Context, f *followed, w *hubloov1.Worksite) {
	i.mu.Lock()
	changed := i.sessions[f.id] == f && i.place(f, w)
	i.mu.Unlock()
	if changed {
		i.refresh(ctx, f, nil)
	}
}

// place keeps the worksite of a session, and watches what runs there while the session holds it,
// in a worksite of the provider of the activity; it reports whether the worksite changed. The
// caller holds mu.
func (i *inspector) place(f *followed, w *hubloov1.Worksite) bool {
	watching := ""
	if w.GetProvider() == i.activity.Name() && w.GetName() != "" && !w.GetReleased() {
		watching = w.GetName()
	}
	if watching != f.watching {
		if f.watching != "" {
			i.activity.Unwatch(f.watching)
		}
		if watching != "" {
			i.activity.Watch(watching)
		}
		f.watching = watching
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if proto.Equal(f.worksite, w) {
		return false
	}
	f.worksite = proto.CloneOf(w)
	return true
}

// folderOf is the folder the agent of a session works in as it starts: its worksite while the
// session holds it, else its folder.
func folderOf(s *hubloov1.Session) string {
	if w := s.GetWorksite(); w.GetDir() != "" && !w.GetReleased() {
		return w.GetDir()
	}
	return s.GetCwd()
}

// move follows the git state of a session in cwd, the folder its agent works in now.
func (i *inspector) move(ctx context.Context, f *followed, cwd string) error {
	i.mu.Lock()
	if i.sessions[f.id] != f || f.cwd == cwd {
		i.mu.Unlock()
		return nil
	}
	f.cwd = cwd
	i.mu.Unlock()
	if cwd == "" {
		return nil
	}
	if err := i.tracker.Track(ctx, f.userID, f.id, cwd); err != nil {
		return fmt.Errorf("follow the git state: %w", err)
	}
	i.mu.Lock()
	gone := i.sessions[f.id] != f
	i.mu.Unlock()
	if gone {
		// Unfollowed while the tracker started: its Untrack may have run before this Track.
		i.tracker.Untrack(f.userID, f.id)
	}
	return nil
}

func (i *inspector) Unfollow(sessionID string) {
	i.mu.Lock()
	f := i.sessions[sessionID]
	delete(i.sessions, sessionID)
	delete(i.viewed, sessionID)
	i.release(sessionID)
	if f != nil && f.watching != "" {
		i.activity.Unwatch(f.watching)
		f.watching = ""
	}
	i.mu.Unlock()
	if f != nil {
		i.tracker.Untrack(f.userID, sessionID)
		f.journaling.Lock()
		f.gone = true
		f.journaling.Unlock()
	}
}

func (i *inspector) View(sessionID string, viewed bool) {
	i.mu.Lock()
	if i.closed {
		i.mu.Unlock()
		return
	}
	if viewed {
		i.viewed[sessionID] = true
	} else {
		delete(i.viewed, sessionID)
	}
	f := i.sessions[sessionID]
	if target, ok := i.targets[sessionID]; ok {
		i.poller.SetFocus(target, i.focused(target))
	}
	i.mu.Unlock()
	if viewed && f != nil {
		i.show(f)
	}
}

func (i *inspector) Action(ctx context.Context, userID, sessionID, moduleID, actionID string) error {
	f := i.session(sessionID)
	in := module.Input{SessionID: sessionID, Now: i.now()}
	if f != nil && f.userID == userID {
		in = i.input(f)
	}
	if err := i.runner.Action(ctx, in, moduleID, actionID); err != nil {
		return fmt.Errorf("run the action: %w", err)
	}
	if f != nil {
		i.refresh(ctx, f, nil)
	}
	return nil
}

func (i *inspector) OnMerged(fn func(userID, sessionID string)) {
	i.mu.Lock()
	defer i.mu.Unlock()
	i.merged = append(i.merged, fn)
}

func (i *inspector) OnDiscard(fn func(ctx context.Context, userID, sessionID string) error) {
	i.mu.Lock()
	defer i.mu.Unlock()
	i.discards = append(i.discards, fn)
}

// discard has the functions of OnDiscard let the worksite of a session go with the work it kept.
func (i *inspector) discard(ctx context.Context, userID, sessionID string) error {
	i.mu.Lock()
	fns := slices.Clone(i.discards)
	i.mu.Unlock()
	var errs []error
	for _, fn := range fns {
		errs = append(errs, fn(ctx, userID, sessionID))
	}
	return errors.Join(errs...)
}

// activityChanged runs the modules of the sessions followed in a worksite whose activity changed.
func (i *inspector) activityChanged(name string) {
	if !i.enter() {
		return
	}
	defer i.callbacks.Done()
	i.mu.Lock()
	var due []*followed
	for _, f := range i.sessions {
		if f.watching == name {
			due = append(due, f)
		}
	}
	i.mu.Unlock()
	for _, f := range due {
		i.refresh(i.ctx, f, nil)
	}
}

func (i *inspector) Close() {
	i.mu.Lock()
	i.closed = true
	i.mu.Unlock()
	for _, unsubscribe := range i.unsubscribe {
		unsubscribe()
	}
	i.cancel()
	i.callbacks.Wait()
	i.merging.Wait()
}

// enter counts a callback or a last look about to run, and reports false once the inspector is
// closed: Close waits for those it counted.
func (i *inspector) enter() bool {
	i.mu.Lock()
	defer i.mu.Unlock()
	if i.closed {
		return false
	}
	i.callbacks.Add(1)
	return true
}

// session returns a followed session, nil when it is not followed.
func (i *inspector) session(sessionID string) *followed {
	i.mu.Lock()
	defer i.mu.Unlock()
	return i.sessions[sessionID]
}

// target returns the target watched for a session, and whether there is one.
func (i *inspector) target(sessionID string) (connector.Target, bool) {
	i.mu.Lock()
	defer i.mu.Unlock()
	target, ok := i.targets[sessionID]
	return target, ok
}

// merge records that the pull request of a session that archives on merge merged: OnMerged is
// told once, as soon as its agent does not work.
func (i *inspector) merge(f *followed) {
	f.mu.Lock()
	if f.merged {
		f.mu.Unlock()
		return
	}
	f.merged = true
	f.archiveDue = f.working
	now := !f.archiveDue
	f.mu.Unlock()
	if now {
		i.mergedTo(f)
	}
}

// mergedTo calls the functions of OnMerged for a session whose pull request merged.
func (i *inspector) mergedTo(f *followed) {
	i.mu.Lock()
	fns := slices.Clone(i.merged)
	if i.closed {
		fns = nil
	}
	i.merging.Add(len(fns))
	i.mu.Unlock()
	for _, fn := range fns {
		go func() {
			defer i.merging.Done()
			fn(f.userID, f.id)
		}()
	}
}

// refresh runs the modules of a session and journals, after the events given, its git state when
// it or its pull request changed and the states of the modules that changed, then publishes them
// all. When the journal fails, the runner forgets the session, so that its next run sends every
// state again.
func (i *inspector) refresh(ctx context.Context, f *followed, events []*hubloov1.Event) {
	f.run.Lock()
	defer f.run.Unlock()
	states, err := i.runner.Run(ctx, i.input(f))
	if err != nil {
		f.log.Warn().Err(err).Msg("compute the modules")
	}
	if i.session(f.id) != f {
		// Unfollowed meanwhile: its modules are not shown any more.
		return
	}
	git := f.gitState()
	if git != nil && !proto.Equal(git, f.sentGit) {
		events = append(events, &hubloov1.Event{Change: &hubloov1.Event_Git{Git: git}})
	} else {
		git = nil
	}
	for _, state := range states {
		events = append(events, &hubloov1.Event{Change: &hubloov1.Event_Module{Module: state}})
	}
	if len(events) == 0 {
		return
	}
	f.journaling.Lock()
	defer f.journaling.Unlock()
	if f.gone {
		return
	}
	if err := i.journal(ctx, f.userID, events); err != nil {
		f.log.Error().Err(err).Msg("journal the modules")
		i.runner.Forget(f.id)
		return
	}
	if git != nil {
		f.sentGit = git
	}
}

// gitState is the git state of a session with the pull request of its branch; nil until the
// tracker sends one.
func (f *followed) gitState() *hubloov1.GitState {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.git == nil {
		return nil
	}
	git := proto.CloneOf(f.git)
	git.PullRequest = pullRequestOf(f.pr, f.summary)
	return git
}

func (i *inspector) PullRequest(sessionID string) *hubloov1.PullRequest {
	f := i.session(sessionID)
	if f == nil {
		return nil
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	return pullRequestOf(f.pr, f.summary)
}

func (i *inspector) WorksBehind(sessionID string) bool {
	f := i.session(sessionID)
	if f == nil {
		return false
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.backgroundRunning() || f.agentRunning()
}

// journal keeps the events in one unit of work, then publishes them, so that a subscriber
// replaying the journal never misses one.
func (i *inspector) journal(ctx context.Context, userID string, events []*hubloov1.Event) error {
	err := i.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		for _, e := range events {
			if _, err := tx.Events().Append(ctx, userID, e); err != nil {
				return err //nolint:wrapcheck // wrapped below
			}
		}
		return nil
	})
	if err != nil {
		return fmt.Errorf("append the events: %w", err)
	}
	for _, e := range events {
		i.bus.Publish(userID, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: e}})
	}
	return nil
}

// input is what the modules of a session read now.
func (i *inspector) input(f *followed) module.Input {
	now := i.now()
	limits, limitsKnown := i.limitsOf(f)
	i.mu.Lock()
	watching := f.watching
	i.mu.Unlock()
	var activity worksite.SiteActivity
	if watching != "" {
		activity = i.activity.Of(watching)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	snap := &snapshot{
		now: now, usage: f.usage, model: f.model, limits: limits, agents: f.agents(now),
		tasks: f.tasks, background: f.backgroundTasks(now), git: proto.CloneOf(f.git),
		project: proto.CloneOf(f.project), summary: f.summary,
		worksite: proto.CloneOf(f.worksite), activity: activity,
		discard: func(ctx context.Context) error { return i.discard(ctx, f.userID, f.id) },
	}
	if f.pr != nil {
		pr := *f.pr
		snap.pr = &pr
	}
	capabilities := []module.Capability{
		module.CapabilityContext, module.CapabilityLimits, module.CapabilityAgents, module.CapabilityTasks,
		module.CapabilityBackgroundTasks,
	}
	if f.git.GetIsRepo() {
		capabilities = append(capabilities, module.CapabilityGit)
	}
	if f.pulls {
		capabilities = append(capabilities, module.CapabilityPullRequests)
	}
	if f.checks {
		capabilities = append(capabilities, module.CapabilityChecks)
	}
	if f.worksite != nil {
		capabilities = append(capabilities, module.CapabilityWorksite)
	}
	return module.Input{
		SessionID: f.id, Now: now, Capabilities: capabilities, Unknown: f.unknown(limitsKnown),
		Usage: snap, Limits: snap, Agents: snap, Tasks: snap, BackgroundTasks: snap, Git: snap,
		PullRequests: snap, Checks: snap, Worksite: snap,
	}
}
