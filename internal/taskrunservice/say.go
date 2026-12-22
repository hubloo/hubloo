package taskrunservice

import (
	"fmt"
	"strings"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/taskrun"
)

// serviceName signs the messages of the service in the conversations.
const serviceName = "Hubloo"

// orchestratorName is the title of the session that drives an execution with agents, which the app
// shows in the language of the user.
const orchestratorName = "Orchestrator"

// reviewerName is the title of a session that reviews a pull request, shown the same way.
const reviewerName = "Reviewer"

// quoted names a task for an agent: its title, and the identifier its tools take.
func quoted(it *hubloov1.Task) string { return fmt.Sprintf("“%s” (%s)", it.GetTitle(), it.GetId()) }

// name names a sub-task of the execution for an agent.
func (sc *scene) name(taskID string) string { return quoted(sc.tree.Task(taskID)) }

// branch is where the session that does a sub-task left its work, for the one that gathers it.
func (sc *scene) branch(sessionID string) string {
	if w := sc.sessions[sessionID].GetWorksite(); w.GetBranch() != "" {
		return fmt.Sprintf(" on the branch %s of %s", w.GetBranch(), w.GetRepository())
	}
	return ""
}

// told is what the driver reads of news, a line each; empty for none.
func (sc *scene) told(news taskrun.News) string {
	var lines, ready []string
	for _, n := range news.Parts {
		name := sc.name(n.TaskID)
		switch n.Fact {
		case taskrun.FactReady:
			ready = append(ready, name)
		case taskrun.FactStarted:
			lines = append(lines, name+" goes on: its agent works again.")
		case taskrun.FactBlocked:
			lines = append(lines, name+" is blocked: its agent waits for the user in its chat.")
		case taskrun.FactFailed:
			lines = append(lines, name+" is blocked: its agent failed. The user takes it up in its chat.")
		case taskrun.FactFinished:
			lines = append(lines, name+" is finished"+sc.branch(n.SessionID)+": check its proofs, gather its work, then call mark_merged.")
		case taskrun.FactHeld:
			lines = append(lines, name+" was put back to do"+sc.branch(n.SessionID)+": what was done stays there, and it starts "+
				"again once the user resumes or launches the execution.")
		case taskrun.FactMerged:
			lines = append(lines, name+" was set done by the user.")
		case taskrun.FactNone:
		}
	}
	if len(ready) > 0 {
		lines = append(lines, "Ready to start: "+strings.Join(ready, ", ")+".")
	}
	if len(news.Unproven) > 0 {
		lines = append(lines, "Everything is done, but the task is blocked: these criteria have no proof. Prove each with "+
			"prove_criterion when the work does prove it, else tell the user what is missing.\n- "+strings.Join(news.Unproven, "\n- "))
	}
	if news.Over {
		lines = append(lines, "The execution is over: everything it started is done. Sum up for the user what was made, in a few lines.")
	}
	return strings.Join(lines, "\n")
}

// joined is texts, a paragraph each, those that say something.
func joined(texts ...string) string {
	kept := make([]string, 0, len(texts))
	for _, text := range texts {
		if text != "" {
			kept = append(kept, text)
		}
	}
	return strings.Join(kept, "\n\n")
}

// others is what an agent cannot guess in a folder without a branch of its own.
const others = "Other agents work in this folder at the same time as you, and so may the user: nothing keeps your changes apart."

// where tells the driver where the work of the sub-tasks of a project is gathered, on a line.
func (sc *scene) where(s taskrun.Site) string {
	line := fmt.Sprintf("- %s: %s", s.Project, s.Worksite.Dir)
	if !s.Shared() {
		return line + fmt.Sprintf(", on %s, the branch of the task.", s.Worksite.Branch)
	}
	line += ", the folder of the user, without a branch for the task. They may work there too: leave the branch it is on, and " +
		"what they did not commit, as they are."
	if sc.exec.Mode != inChat {
		line += " Its agents start there at the same time: how each keeps its changes apart, and where you gather them, is yours to " +
			"settle with them."
	}
	return line
}

// launching is what the user asks for by launching an execution, said in the conversation: an agent that
// decides alone what it may do reads the messages, and not the text of the session.
const launching = "By launching it, they ask you to push the branch of the task in each repository, to open a draft pull " +
	"request from it, to have it reviewed and to mark it ready. They merge it themselves."

// opening is the first message of the driver of an execution, news being what is ready.
func (sc *scene) opening(news string) string {
	how := "Each sub-task is done by an agent of its own: start those that are ready, several at once, and gather their work."
	if sc.exec.Mode == inChat {
		how = "You do the sub-tasks yourself in this chat, one after the other: start one, do it, then call mark_merged."
	}
	where := []string{"The projects, and where the work of the sub-tasks is gathered:"}
	for _, s := range sc.exec.Sites {
		where = append(where, sc.where(s))
	}
	if len(where) == 1 {
		where = nil
	}
	var pulls []string
	for _, r := range sc.exec.Reviews {
		if !r.Merged {
			pulls = append(pulls, r.URL)
		}
	}
	known := ""
	if len(pulls) > 0 {
		known = "Pull requests an earlier execution opened: " + strings.Join(pulls, ", ") + ". Go on with each while it is open."
	}
	return joined("The user launched the execution of "+quoted(sc.it)+". "+how, launching, strings.Join(where, "\n"), known, news)
}

// order is the first message of the agent of a sub-task: sess is its session, which works in the folder of
// the user when no site could be prepared for it, and earlier the branch another agent left it on.
func (sc *scene) order(p *taskrun.Part, sess *hubloov1.Session, earlier string) string {
	site, _ := sc.exec.Site(project(sc.it, sc.tree.Task(p.TaskID), sc.exec))
	where := others
	if !site.Shared() && sess.GetWorksite().GetBranch() != "" {
		where = fmt.Sprintf("You work on a branch of your own, started from %s, the branch of the task: rebase on it before you finish.",
			site.Worksite.Branch)
	}
	if earlier != "" {
		where += "\n" + fmt.Sprintf("Another agent began it on the branch %s: take what is worth keeping.", earlier)
	}
	return joined(fmt.Sprintf("Do the sub-task %s of %s.", sc.name(p.TaskID), quoted(sc.it)), where, sc.noted(p))
}

// noted is what the orchestrator adds for the agent of a sub-task.
func (sc *scene) noted(p *taskrun.Part) string {
	if p.Note == "" {
		return ""
	}
	return "The orchestrator adds: " + p.Note
}
