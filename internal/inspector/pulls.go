package inspector

import (
	"context"
	"math"

	"github.com/hubloo/hubloo/internal/connector"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// watch takes the git state of a session and its project, and watches the pull request of w in
// place of the one it watched; nil watches none. The git state and the pull request change in one
// step, so a refresh never pairs a new branch with the pull request of the old one. A target
// another session already watches gives at once what was last read of it. A session that archives
// on merge and leaves a branch whose pull request was open, as gh pr merge --delete-branch does,
// has that pull request read one last time.
func (i *inspector) watch(f *followed, w *watched, git *hubloov1.GitState, p *hubloov1.Project) {
	i.mu.Lock()
	if i.sessions[f.id] != f {
		// Unfollowed meanwhile.
		i.mu.Unlock()
		return
	}
	old, had := i.targets[f.id]
	if (had && w != nil && old == w.target) || (!had && w == nil) {
		f.mu.Lock()
		f.git, f.project = git, p
		f.mu.Unlock()
		i.mu.Unlock()
		return
	}
	i.release(f.id)
	watching := w != nil && i.acquire(f.id, w.target)
	f.mu.Lock()
	f.git, f.project = git, p
	leftOpen := had && f.archiveOnMerge && f.pr != nil && f.pr.State == connector.PullRequestOpen
	f.pulls, f.checks = watching, watching && w.checks
	f.pr, f.summary = nil, connector.CheckSummary{}
	if last, ok := i.last[w.targetOrZero()]; ok && watching {
		f.pr, f.summary = clonePullRequest(last.PullRequest), last.Checks
	}
	f.mu.Unlock()
	i.mu.Unlock()
	if leftOpen {
		i.lastLook(f, old)
	}
}

// targetOrZero is the target of w, the zero target when w is nil.
func (w *watched) targetOrZero() connector.Target {
	if w == nil {
		return connector.Target{}
	}
	return w.target
}

// lastLook reads once, on a goroutine of its own, the pull request of a branch a session left,
// and archives the session when it merged.
func (i *inspector) lastLook(f *followed, target connector.Target) {
	if !i.enter() {
		return
	}
	go func() {
		defer i.callbacks.Done()
		c, err := i.connectors.For(target.Repo)
		if err != nil {
			return
		}
		pulls, ok := connector.As[connector.PullRequests](c)
		if !ok {
			return
		}
		pr, err := pulls.ForBranch(i.ctx, target.Credential, target.Repo, target.Branch)
		if err != nil {
			f.log.Warn().Err(err).Msg("read the pull request of the branch left")
			return
		}
		if pr != nil && pr.State == connector.PullRequestMerged && i.session(f.id) == f {
			i.merge(f)
		}
	}()
}

// acquire adds a session to the watchers of target, which the poller starts watching with its
// first session. It reports false when the poller refuses it. The caller holds the lock.
func (i *inspector) acquire(sessionID string, target connector.Target) bool {
	sessions := i.watchers[target]
	if sessions == nil {
		if err := i.poller.Watch(target); err != nil {
			i.log.Warn().Err(err).Str("session_id", sessionID).Stringer("repo", target.Repo).Msg("watch the pull request")
			return false
		}
		sessions = map[string]bool{}
		i.watchers[target] = sessions
	}
	sessions[sessionID] = true
	i.targets[sessionID] = target
	i.poller.SetFocus(target, i.focused(target))
	return true
}

// release takes a session out of the watchers of its target, which the poller stops watching
// with its last session. The caller holds the lock.
func (i *inspector) release(sessionID string) {
	target, ok := i.targets[sessionID]
	if !ok {
		return
	}
	delete(i.targets, sessionID)
	sessions := i.watchers[target]
	delete(sessions, sessionID)
	if len(sessions) > 0 {
		i.poller.SetFocus(target, i.focused(target))
		return
	}
	delete(i.watchers, target)
	delete(i.last, target)
	i.poller.Unwatch(target)
}

// focused tells whether the app shows one of the sessions of a target. The caller holds the lock.
func (i *inspector) focused(target connector.Target) bool {
	for sessionID := range i.watchers[target] {
		if i.viewed[sessionID] {
			return true
		}
	}
	return false
}

// pullChanged takes a new pull request, or new checks, of a watched target: the modules of each
// of its sessions run again, and a session that archives on merge is archived once its pull
// request is seen going from open to merged.
func (i *inspector) pullChanged(u connector.Update) {
	if !i.enter() {
		return
	}
	defer i.callbacks.Done()
	i.mu.Lock()
	sessions := i.watchers[u.Target]
	if sessions == nil {
		i.mu.Unlock()
		return
	}
	i.last[u.Target] = u
	var changed, merged []*followed
	for sessionID := range sessions {
		f := i.sessions[sessionID]
		if f == nil {
			continue
		}
		f.mu.Lock()
		was := f.pr
		f.pr, f.summary = clonePullRequest(u.PullRequest), u.Checks
		if f.archiveOnMerge && was != nil && was.State == connector.PullRequestOpen &&
			f.pr != nil && f.pr.State == connector.PullRequestMerged {
			merged = append(merged, f)
		}
		f.mu.Unlock()
		changed = append(changed, f)
	}
	i.mu.Unlock()
	ctx := context.Background()
	for _, f := range changed {
		i.refresh(ctx, f, nil)
	}
	for _, f := range merged {
		i.merge(f)
	}
}

// pullRequestOf is a pull request and the checks of its head as the git state carries them; nil
// without a pull request.
func pullRequestOf(pr *connector.PullRequest, checks connector.CheckSummary) *hubloov1.PullRequest {
	if pr == nil {
		return nil
	}
	out := &hubloov1.PullRequest{
		Number: int32(min(pr.Number, math.MaxInt32)), //nolint:gosec // bounded above
		State:  pullRequestStateProtos[pr.State],
		Checks: checksStateProtos[checks.Status()],
	}
	if out.GetState() == hubloov1.PullRequestState_PULL_REQUEST_STATE_OPEN && pr.Draft {
		out.State = hubloov1.PullRequestState_PULL_REQUEST_STATE_DRAFT
	}
	return out
}

var pullRequestStateProtos = map[connector.PullRequestState]hubloov1.PullRequestState{
	connector.PullRequestOpen:   hubloov1.PullRequestState_PULL_REQUEST_STATE_OPEN,
	connector.PullRequestMerged: hubloov1.PullRequestState_PULL_REQUEST_STATE_MERGED,
	connector.PullRequestClosed: hubloov1.PullRequestState_PULL_REQUEST_STATE_CLOSED,
}

// checksStateProtos sums the statuses up for the sidebar: a check cancelled or skipped as a whole
// says nothing worth an icon.
var checksStateProtos = map[connector.CheckStatus]hubloov1.ChecksState{
	connector.CheckQueued:  hubloov1.ChecksState_CHECKS_STATE_RUNNING,
	connector.CheckRunning: hubloov1.ChecksState_CHECKS_STATE_RUNNING,
	connector.CheckSuccess: hubloov1.ChecksState_CHECKS_STATE_SUCCEEDED,
	connector.CheckFailure: hubloov1.ChecksState_CHECKS_STATE_FAILED,
}

func clonePullRequest(pr *connector.PullRequest) *connector.PullRequest {
	if pr == nil {
		return nil
	}
	out := *pr
	return &out
}
