package taskrunservice

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskrun/runtools"
	"github.com/hubloo/hubloo/internal/taskservice"
)

// agents is what the tools of the agents do to their executions. It needs no session service, which
// needs the tools: what has to follow in the sessions follows the change (Engine.ring).
type agents struct{ engine *Engine }

// NewAgents returns what the tools of the executions act on.
func NewAgents(engine *Engine) runtools.Execution { return &agents{engine: engine} }

func refused(format string, args ...any) error {
	return taskrun.RefusedError{Why: fmt.Sprintf(format, args...)}
}

// act runs fn on the execution under way a session belongs to, and returns what fn answers.
func (a *agents) act(ctx context.Context, userID, sessionID string, fn func(sc *scene) (string, error)) (answer string, err error) {
	err = a.engine.change(ctx, userID, func(w *work) error {
		e, err := w.tx.Executions().OfSession(w.ctx, userID, sessionID)
		if errors.Is(err, taskrun.ErrNotFound) || err == nil && e.State == ended {
			return refused("The execution is over: nothing is started, gathered nor reviewed any more. " +
				"Do what the user asks in this chat, and nothing else.")
		}
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		sc, err := w.scene(e)
		if err != nil {
			return err
		}
		answer, err = fn(sc)
		return err
	})
	return answer, err
}

// mine returns the part of the execution a session does now, or did last; nil for none.
func (sc *scene) mine(sessionID string) *taskrun.Part {
	var found *taskrun.Part
	for _, p := range sc.exec.Parts {
		if p.SessionID == sessionID && (found == nil || p.State == taskrun.PartStarted) {
			found = p
		}
	}
	return found
}

func (a *agents) Block(ctx context.Context, userID, sessionID, reason string) (string, error) {
	reason, err := taskservice.CheckReason(reason)
	if why, ok := taskservice.Reason(err); ok {
		return "", refused("Nothing is blocked: %s.", why)
	}
	if err != nil {
		return "", err //nolint:wrapcheck // says what failed
	}
	return a.act(ctx, userID, sessionID, func(sc *scene) (string, error) {
		it := sc.it
		if p := sc.mine(sessionID); p != nil && (p.State == taskrun.PartStarted || sc.revises(p)) {
			it, p.State, p.Blocked = sc.tree.Task(p.TaskID), taskrun.PartStarted, taskrun.CauseAsked
		} else if sessionID == sc.exec.SessionID {
			sc.exec.Blocked = taskrun.CauseAsked
		} else {
			return "", refused("You do no sub-task now: there is nothing to block.")
		}
		if err := sc.block(it, reason); err != nil {
			return "", err
		}
		if it == sc.it {
			if err := sc.follow(it); err != nil {
				return "", err
			}
		}
		news, err := sc.advance()
		if err != nil {
			return "", err
		}
		return quoted(it) + " is blocked. Ask your question as the last message of your turn, then stop: the next message of the user " +
			"unblocks it.", sc.tell(news)
	})
}

// revises tells whether the agent of a sub-task that is finished, or merged, may take it up again, as
// for the changes asked of it. The one chat has nobody ask it for any.
func (sc *scene) revises(p *taskrun.Part) bool {
	return p.SessionID != sc.exec.SessionID && (p.State == taskrun.PartFinished || p.State == taskrun.PartMerged)
}

func (a *agents) Finish(ctx context.Context, userID, sessionID string) (string, error) {
	return a.act(ctx, userID, sessionID, func(sc *scene) (string, error) {
		p := sc.mine(sessionID)
		if p == nil {
			return "", refused("You do no sub-task of this execution.")
		}
		it := sc.tree.Task(p.TaskID)
		if err := met(it); err != nil {
			return "", err
		}
		p.State, p.Blocked = taskrun.PartFinished, taskrun.CauseNone
		if p.Told == taskrun.FactFinished {
			// Finished once more, after changes: the orchestrator has more to gather.
			p.Told = taskrun.FactStarted
		}
		if err := sc.set(it, running); err != nil {
			return "", err
		}
		news, err := sc.advance()
		if err != nil {
			return "", err
		}
		return quoted(it) + " is finished: the orchestrator gathers its work. End your turn.", sc.tell(news)
	})
}

// met refuses a sub-task with a criterion that is not.
func met(it *hubloov1.Task) error {
	var unmet []string
	for _, c := range it.GetCriteria() {
		if !c.GetDone() {
			unmet = append(unmet, fmt.Sprintf("- %s (%s)", c.GetText(), c.GetId()))
		}
	}
	if len(unmet) == 0 {
		return nil
	}
	return refused("%s is not done: these criteria have no proof yet. Prove each with prove_criterion, or call block_task when one "+
		"cannot be.\n%s", quoted(it), strings.Join(unmet, "\n"))
}

func (a *agents) Message(ctx context.Context, userID, sessionID, to, text string) (string, error) {
	return a.act(ctx, userID, sessionID, func(sc *scene) (string, error) {
		target := sc.address(strings.TrimSpace(to))
		switch {
		case strings.TrimSpace(text) == "":
			return "", refused("The message is empty.")
		case target == "":
			return "", refused("No agent answers for %q: give the identifier of a sub-task an agent was started for, \"orchestrator\", "+
				"or the address of a pull request under review.", to)
		case target == sessionID:
			return "", refused("That is you.")
		}
		name, from := sc.author(sessionID)
		return "The message is sent.", sc.send(sessionID, name, target, from+" writes to you:\n\n"+text)
	})
}

// address returns the session of the agent that answers for to: a sub-task, a pull request or the
// orchestrator, by its name or by its task; empty for none, or for one that is gone.
func (sc *scene) address(to string) string {
	sessionID := ""
	if to == "orchestrator" || to == sc.it.GetId() {
		sessionID = sc.exec.SessionID
	} else if p := sc.exec.Part(to); p != nil {
		sessionID = p.SessionID
	} else if r := sc.exec.Review(to); r != nil {
		sessionID = r.SessionID
	}
	if sc.sessions[sessionID] == nil {
		return ""
	}
	return sessionID
}

// author names the agent of a session, for the conversation it writes to, and for the agent that reads
// it, which answers by the identifier given.
func (sc *scene) author(sessionID string) (name, from string) {
	if sessionID == sc.exec.SessionID {
		return orchestratorName, "The orchestrator"
	}
	for _, r := range sc.exec.Reviews {
		if r.SessionID == sessionID {
			return sc.it.GetTitle(), "The reviewer of " + r.URL
		}
	}
	it := sc.it
	if p := sc.mine(sessionID); p != nil {
		it = sc.tree.Task(p.TaskID)
	}
	return it.GetTitle(), "The agent of " + quoted(it)
}

func (a *agents) StartSubtasks(ctx context.Context, userID, sessionID string, subtasks []runtools.Start) (string, error) {
	return a.act(ctx, userID, sessionID, func(sc *scene) (string, error) {
		if sc.exec.State == paused {
			return "", refused("The user paused the execution: nothing new starts until they resume it. You get a message then.")
		}
		alone := sc.exec.Mode == inChat
		if alone && (len(subtasks) != 1 || sc.mine(sessionID) != nil && sc.mine(sessionID).State == taskrun.PartStarted) {
			return "", refused("You do the sub-tasks one after the other: end the one under way with mark_merged, then start one.")
		}
		var names []string
		for _, s := range subtasks {
			if !slices.Contains(sc.exec.Ready(sc.tree), s.TaskID) {
				return "", refused("%s", sc.unready(s.TaskID))
			}
			p := sc.exec.Part(s.TaskID)
			p.State, p.Told, p.Note = taskrun.PartStarted, taskrun.FactStarted, strings.TrimSpace(s.Note)
			switch {
			case alone:
				p.SessionID = sessionID
			case sc.sessions[p.SessionID] == nil:
				p.SessionID = ""
			default:
				if err := sc.send("", serviceName, p.SessionID, joined("The execution goes on: take "+sc.name(p.TaskID)+
					" up again where you left it.", sc.noted(p))); err != nil {
					return "", err
				}
				// Its message is on its way: its agent rests no longer.
				agent := sc.view.Agents[p.SessionID]
				agent.Awaits = true
				sc.view.Agents[p.SessionID] = agent
			}
			if err := sc.set(sc.tree.Task(s.TaskID), running); err != nil {
				return "", err
			}
			names = append(names, sc.name(s.TaskID))
		}
		news, err := sc.advance()
		if err != nil {
			return "", err
		}
		then := "You get a message as each is finished, blocked or fails: end your turn meanwhile."
		if alone {
			then = "Do it now."
		}
		return joined("Started: "+strings.Join(names, ", ")+". "+then, news), nil
	})
}

// unready says why a sub-task cannot start.
func (sc *scene) unready(taskID string) string {
	it, p := sc.tree.Task(taskID), sc.exec.Part(taskID)
	if it == nil || it.GetParentId() != sc.it.GetId() {
		return fmt.Sprintf("%q is not a sub-task of %s.", taskID, quoted(sc.it))
	}
	name := quoted(it)
	if len(sc.tree.Subtasks(taskID)) > 0 {
		return name + " holds sub-tasks: the user launches it on its own page."
	}
	if p == nil || p.State == taskrun.PartHeld {
		return name + " starts once the user resumes or launches the execution: it was added, put back to do or taken by hand since."
	}
	if p.State != taskrun.PartWaiting {
		return name + " was started already."
	}
	var left []string
	for _, id := range it.GetWaitsForIds() {
		if other := sc.tree.Task(id); other.GetStatus() != done {
			left = append(left, quoted(other))
		}
	}
	if len(left) == 0 {
		return name + " starts once the place its project is worked in is prepared: you get a message then."
	}
	return name + " still waits for " + strings.Join(left, ", ") + "."
}

func (a *agents) MarkMerged(ctx context.Context, userID, sessionID, taskID string, unchanged bool) (string, error) {
	return a.act(ctx, userID, sessionID, func(sc *scene) (string, error) {
		p := sc.exec.Part(taskID)
		if p == nil {
			return "", refused("%q is not a sub-task of this execution.", taskID)
		}
		it := sc.tree.Task(taskID)
		switch {
		case p.State == taskrun.PartMerged:
			return "", refused("%s is merged already.", quoted(it))
		case p.State == taskrun.PartStarted && p.SessionID == sessionID:
			if err := met(it); err != nil {
				return "", err
			}
		case p.State != taskrun.PartFinished:
			return "", refused("%s is not finished: its agent says so, and you get a message then.", quoted(it))
		}
		site, _ := sc.exec.Site(project(sc.it, it, sc.exec))
		repository := site.Worksite.Repository
		if !site.Shared() && !unchanged {
			if !slices.ContainsFunc(sc.it.GetPullRequests(), func(pull *hubloov1.TaskPullRequest) bool {
				return pull.GetRepository() == repository && !merged(sc.exec, pull.GetUrl())
			}) {
				return "", refused("The task has no open pull request in %s yet: push %s, open a draft pull request with gh, record it with "+
					"record_pull_request, then call mark_merged again. When the sub-task changed nothing, say so with unchanged.",
					repository, site.Worksite.Branch)
			}
		}
		if !unchanged {
			for _, r := range sc.exec.Reviews {
				if feeds(sc.exec, site, r.Repository) {
					sc.exec.Changed(r.Repository)
				}
			}
		}
		p.State, p.Told, p.Blocked = taskrun.PartMerged, taskrun.FactMerged, taskrun.CauseNone
		if err := sc.set(it, done); err != nil {
			return "", err
		}
		if sc.exec.Mode == inChat {
			// The one chat chooses its next sub-task now: it is told again all that is ready.
			for _, left := range sc.exec.Parts {
				if left.State == taskrun.PartWaiting {
					left.Told = taskrun.FactNone
				}
			}
		}
		news, err := sc.advance()
		if err != nil {
			return "", err
		}
		return joined(quoted(it)+" is done.", sc.toReview(), news), nil
	})
}

// merged tells whether an execution knows a pull request as merged.
func merged(e *taskrun.Execution, url string) bool {
	r := e.Review(url)
	return r != nil && r.Merged
}

// toReview says which pull requests wait for a review, once nothing is left to gather for them; empty
// for none.
func (sc *scene) toReview() string {
	var left []taskrun.Site
	for _, p := range sc.exec.Parts {
		if p.State != taskrun.PartMerged && p.State != taskrun.PartHeld {
			site, _ := sc.exec.Site(project(sc.it, sc.tree.Task(p.TaskID), sc.exec))
			left = append(left, site)
		}
	}
	var urls []string
	for _, r := range sc.exec.Reviews {
		waits := slices.ContainsFunc(left, func(site taskrun.Site) bool { return feeds(sc.exec, site, r.Repository) })
		if !r.Merged && !waits && (r.State == taskrun.ReviewNone || r.State == taskrun.ReviewChanges) {
			urls = append(urls, r.URL)
		}
	}
	if len(urls) == 0 {
		return ""
	}
	return "Nothing is left to gather for " + strings.Join(urls, ", ") + ": mark it ready with gh, then call start_review."
}

// feeds tells whether the work of a site goes to the pull requests of a repository. That of any site may
// when none is known to be of the repository, as for a folder without a remote, or a fork.
func feeds(e *taskrun.Execution, site taskrun.Site, repository string) bool {
	return of(site, repository) || !slices.ContainsFunc(e.Sites, func(s taskrun.Site) bool { return of(s, repository) })
}

// project returns the project a sub-task is about: that of its folder, else the first of the execution.
func project(it, sub *hubloov1.Task, e *taskrun.Execution) string {
	if f := taskrun.FolderOf(it, sub); f != nil {
		return taskrun.Project(f)
	}
	if len(e.Sites) > 0 {
		return e.Sites[0].Project
	}
	return ""
}

func (a *agents) StartReview(ctx context.Context, userID, sessionID, url string) (string, error) {
	return a.act(ctx, userID, sessionID, func(sc *scene) (string, error) {
		url := strings.TrimSpace(url)
		if !slices.ContainsFunc(sc.it.GetPullRequests(), func(pull *hubloov1.TaskPullRequest) bool { return pull.GetUrl() == url }) {
			return "", refused("%s is not a pull request of %s: record it with record_pull_request first.", url, quoted(sc.it))
		}
		r := sc.exec.Review(url)
		if r == nil {
			r = &taskrun.Review{URL: url}
			for _, pull := range sc.it.GetPullRequests() {
				if pull.GetUrl() == url {
					r.Repository = pull.GetRepository()
				}
			}
			sc.exec.Reviews = append(sc.exec.Reviews, r)
		}
		if r.State == taskrun.ReviewAsked {
			return "", refused("Its review is under way: you get a message once it ends.")
		}
		said := "A reviewer reads " + url + ". You get a message once the review ends: end your turn meanwhile."
		if sc.exec.State == paused {
			r.State = taskrun.ReviewHeld
			said = "The user paused the execution: a reviewer reads " + url + " once they resume it. End your turn meanwhile."
		} else if err := sc.review(r); err != nil {
			return "", err
		}
		news, err := sc.advance()
		if err != nil {
			return "", err
		}
		return joined(said, news), nil
	})
}

// review has a pull request read by the reviewer who read it before, else by one to open.
func (sc *scene) review(r *taskrun.Review) error {
	r.State = taskrun.ReviewAsked
	if sc.sessions[r.SessionID] == nil {
		r.SessionID = ""
		return nil
	}
	agent := sc.view.Agents[r.SessionID]
	agent.Awaits = true
	sc.view.Agents[r.SessionID] = agent
	return sc.send("", serviceName, r.SessionID, r.URL+" changed since your review. Read it again, then call finish_review.")
}

func (a *agents) FinishReview(ctx context.Context, userID, sessionID, changes string) (string, error) {
	return a.act(ctx, userID, sessionID, func(sc *scene) (string, error) {
		at := slices.IndexFunc(sc.exec.Reviews, func(r *taskrun.Review) bool {
			return r.SessionID == sessionID && r.State == taskrun.ReviewAsked
		})
		if at < 0 {
			return "", refused("No review is asked of you now.")
		}
		r := sc.exec.Reviews[at]
		name, from := sc.author(sessionID)
		said := from + " approves it."
		r.State = taskrun.ReviewApproved
		if changes = strings.TrimSpace(changes); changes != "" {
			r.State = taskrun.ReviewChanges
			how := "Give them to the agents of the sub-tasks concerned with message_agent, gather their work again"
			if sc.exec.Mode == inChat {
				how = "Make them here and push them"
			}
			said = from + " asks for changes. " + how + ", then call start_review.\n\n" + changes
		}
		news, err := sc.advance()
		if err != nil {
			return "", err
		}
		return "The review is over: the orchestrator has it. End your turn.", sc.send(sessionID, name, sc.exec.SessionID, joined(said, news))
	})
}
