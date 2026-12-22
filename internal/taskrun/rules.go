package taskrun

import (
	"slices"
	"time"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
)

// The statuses, the modes and the states, under shorter names.
const (
	todo    = hubloov1.TaskStatus_TASK_STATUS_TODO
	running = hubloov1.TaskStatus_TASK_STATUS_RUNNING
	blocked = hubloov1.TaskStatus_TASK_STATUS_BLOCKED
	review  = hubloov1.TaskStatus_TASK_STATUS_REVIEW
	done    = hubloov1.TaskStatus_TASK_STATUS_DONE

	inChat = hubloov1.TaskExecutionMode_TASK_EXECUTION_MODE_CHAT

	goes   = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_RUNNING
	paused = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_PAUSED
	ended  = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_ENDED
)

// Agent is what the rules read of the session of an agent.
type Agent struct {
	State hubloov1.SessionState
	// Asks tells that it waits for the user to allow a tool or to answer a card.
	Asks bool
	// Awaits tells that a message is on its way to it.
	Awaits bool
	// WorksBehind tells that work of its own goes on in the background, whose end wakes it.
	WorksBehind bool
	// Since is when its session last changed.
	Since time.Time
}

// Rests tells whether the agent does nothing and waits for nothing but a message, so that stopping it
// loses nothing.
func (a Agent) Rests() bool {
	return a.State == hubloov1.SessionState_SESSION_STATE_WAITING && !a.Asks && !a.Awaits && !a.WorksBehind
}

// Rest is how long an agent stays quiet before it is taken for one that waits for the user: between
// two turns, it rests for a moment.
const Rest = 5 * time.Second

// Background is how long an agent may stay quiet for its work in the background before it is taken for
// one that waits for the user all the same: a server it left running never ends.
const Background = 30 * time.Minute

// View is what the rules read around an execution, as it stands now.
type View struct {
	// Tree holds the task of the execution, its sub-tasks and what they wait for.
	Tree *task.Tree
	// Agents are the sessions of the execution, by identifier; one that is missing was deleted.
	Agents map[string]Agent
	// Chats are the chats that did a sub-task by hand on a branch no execution gathered yet, by
	// sub-task.
	Chats map[string]string
	Now   time.Time
}

// cause returns why the agent of a session cannot go on, was being why it could not before. status is
// that of its task: a message of the user in its chat leaves it blocked no longer. An agent that just
// came to rest has the outcome look again soon.
func (v View) cause(sessionID string, was Cause, status hubloov1.TaskStatus, out *Outcome) Cause {
	a := v.Agents[sessionID]
	switch {
	case a.State == hubloov1.SessionState_SESSION_STATE_FAILED:
		return CauseFailed
	case a.Asks:
		return CausePermission
	case (was == CauseAsked || was == CauseStopped) && status == blocked:
		return was
	case was == CauseAsked, was == CauseStopped:
		// Its agent is about to read the answer.
		out.Soon = true
		return CauseNone
	case a.Awaits, a.State == hubloov1.SessionState_SESSION_STATE_WORKING,
		a.State == hubloov1.SessionState_SESSION_STATE_STARTING, a.State == hubloov1.SessionState_SESSION_STATE_INTERRUPTED:
		return CauseNone
	case v.Now.Sub(a.Since) < Rest, a.WorksBehind && v.Now.Sub(a.Since) < Background:
		out.Soon = true
		return CauseNone
	default:
		return CauseIdle
	}
}

// News is what the driver of an execution has to be told, each thing once.
type News struct {
	// Parts are the sub-tasks that changed.
	Parts []PartNews
	// Unproven are the criteria of the task without proof, the one thing left.
	Unproven []string
	// Over tells that the execution ended.
	Over bool
}

// Empty tells whether there is nothing to tell.
func (n News) Empty() bool { return len(n.Parts) == 0 && len(n.Unproven) == 0 && !n.Over }

// PartNews is a sub-task that changed.
type PartNews struct {
	TaskID, SessionID string
	Fact              Fact
}

// Outcome is what follows from the state of an execution.
type Outcome struct {
	// Status is the one of the task of the execution.
	Status hubloov1.TaskStatus
	// Subtasks are the statuses of the sub-tasks that change, by sub-task.
	Subtasks map[string]hubloov1.TaskStatus
	News     News
	// Soon asks to look again after Rest: an agent came to rest, for a moment or for good.
	Soon bool
}

// status is the one of a sub-task once the outcome applies.
func (o Outcome) status(it *hubloov1.Task) hubloov1.TaskStatus {
	if status, changed := o.Subtasks[it.GetId()]; changed {
		return status
	}
	return it.GetStatus()
}

// TakeIn takes in the sub-tasks to do among subtasks, those held included, and lets the execution go.
// The driver is told again which are ready.
func (e *Execution) TakeIn(subtasks []*hubloov1.Task) {
	for _, sub := range subtasks {
		if sub.GetStatus() != todo {
			continue
		}
		p := e.Part(sub.GetId())
		if p == nil {
			p = &Part{TaskID: sub.GetId()}
			e.Parts = append(e.Parts, p)
		}
		p.State, p.Told, p.Blocked = PartWaiting, FactNone, CauseNone
	}
	e.State = goes
}

// Unplaced returns a folder of each project a sub-task left to start is about and the execution has no
// site for, as one the user added since the launch. The sites of the launch are prepared together, before
// anything starts. None is while the execution is paused.
func (e *Execution) Unplaced(tree *task.Tree) []*hubloov1.TaskFolder {
	var folders []*hubloov1.TaskFolder
	for _, p := range e.Parts {
		f := e.unplaced(tree, p)
		if f != nil && !slices.ContainsFunc(folders, func(one *hubloov1.TaskFolder) bool { return Project(one) == Project(f) }) {
			folders = append(folders, f)
		}
	}
	return folders
}

// unplaced returns the folder of a sub-task left to start when the execution has no site for its project,
// else nil.
func (e *Execution) unplaced(tree *task.Tree, p *Part) *hubloov1.TaskFolder {
	sub := tree.Task(p.TaskID)
	if e.State != goes || len(e.Sites) == 0 || p.State != PartWaiting || sub.GetStatus() != todo {
		return nil
	}
	f := FolderOf(tree.Task(e.TaskID), sub)
	if f == nil {
		return nil
	}
	if _, known := e.Site(Project(f)); known {
		return nil
	}
	return f
}

// Ready returns the sub-tasks that can start now: taken in, to do, not cut further, with nothing left
// of what they wait for, and a site for their project. None is while the execution is paused.
func (e *Execution) Ready(tree *task.Tree) []string {
	if e.State != goes {
		return nil
	}
	var ready []string
	for _, p := range e.Parts {
		it := tree.Task(p.TaskID)
		if p.State != PartWaiting || it.GetStatus() != todo || len(tree.Subtasks(p.TaskID)) > 0 || e.unplaced(tree, p) != nil {
			continue
		}
		if !slices.ContainsFunc(it.GetWaitsForIds(), func(id string) bool { return tree.Task(id).GetStatus() != done }) {
			ready = append(ready, p.TaskID)
		}
	}
	return ready
}

// CanStart tells whether a sub-task taken in may start in this execution, now or once others are done.
func (e *Execution) CanStart(tree *task.Tree, taskID string) bool {
	if p := e.Part(taskID); p == nil || p.State != PartWaiting || len(tree.Subtasks(taskID)) > 0 {
		return false
	}
	for _, id := range tree.Task(taskID).GetWaitsForIds() {
		// One that is not to do is done, or somebody does it.
		if other := tree.Task(id); other.GetStatus() == todo && !e.CanStart(tree, id) {
			return false
		}
	}
	return true
}

// Changed records that work was merged into the pull requests of a repository: those already
// approved have to be reviewed again.
func (e *Execution) Changed(repository string) {
	for _, r := range e.Reviews {
		if r.Repository == repository && r.State == ReviewApproved && !r.Merged {
			r.State = ReviewNone
		}
	}
}

// Stop ends the execution before its end, and returns the sub-tasks its agents were doing, which go
// back to do. What they did stays on their branches.
func (e *Execution) Stop() []string {
	var left []string
	for _, p := range e.Parts {
		if p.State == PartStarted || p.State == PartFinished {
			p.State, p.Blocked = PartHeld, CauseNone
			left = append(left, p.TaskID)
		}
	}
	e.State, e.Blocked = ended, CauseNone
	return left
}

// Advance brings the execution up to date with the view, and returns what follows: the statuses that
// change and what the driver has to be told. It changes nothing once the execution ended.
func (e *Execution) Advance(v View) Outcome {
	it := v.Tree.Task(e.TaskID)
	out := Outcome{Status: it.GetStatus(), Subtasks: map[string]hubloov1.TaskStatus{}}
	if e.State == ended {
		return out
	}
	if _, there := v.Agents[e.SessionID]; e.SessionID != "" && !there {
		// The user deleted the chat of the driver: nobody drives the execution any more.
		for _, taskID := range e.Stop() {
			if status := v.Tree.Task(taskID).GetStatus(); status == running || status == blocked {
				out.Subtasks[taskID] = todo
			}
		}
		out.Status = todo
		return out
	}
	subtasks := v.Tree.Subtasks(e.TaskID)
	for _, sub := range subtasks {
		e.follow(v, sub, &out)
	}
	e.know(it.GetPullRequests())
	e.tell(v, &out)
	out.Status = e.settle(v, it, subtasks, &out)
	return out
}

// follow brings the part of a sub-task up to date with its status, which the user may have set, and
// with its agent.
func (e *Execution) follow(v View, sub *hubloov1.Task, out *Outcome) {
	taskID, status := sub.GetId(), sub.GetStatus()
	p := e.Part(taskID)
	if p != nil && p.SessionID == "" && status != todo && (p.State == PartWaiting || p.State == PartHeld) {
		// Somebody took it by hand: it is left alone.
		e.Parts = slices.DeleteFunc(e.Parts, func(one *Part) bool { return one == p })
		p = nil
	}
	if p == nil {
		if chat := v.Chats[taskID]; chat != "" && status == done {
			e.Parts = append(e.Parts, &Part{TaskID: taskID, State: PartFinished, SessionID: chat})
		}
		return
	}
	agent, there := v.Agents[p.SessionID]
	switch works := agent.State == hubloov1.SessionState_SESSION_STATE_WORKING; {
	case status == todo && p.State != PartWaiting:
		p.State, p.Blocked = PartHeld, CauseNone
	case status == done && (p.State == PartStarted || p.State == PartHeld || p.State == PartWaiting):
		p.State, p.Blocked = PartFinished, CauseNone
		if e.Mode == inChat {
			p.State = PartMerged
		}
	case (status == running || status == blocked) && works && p.State != PartStarted && p.State != PartFinished:
		// Its agent took it up again, as the user asked in its chat.
		p.State = PartStarted
	}
	if p.State != PartStarted || status == review || p.SessionID == "" {
		return
	}
	if !there {
		// The user deleted its chat: nobody does it any more.
		p.State, p.SessionID, p.Blocked = PartHeld, "", CauseNone
		out.Subtasks[taskID] = todo
		return
	}
	p.Blocked = v.cause(p.SessionID, p.Blocked, status, out)
	want := running
	if p.Blocked != CauseNone {
		want = blocked
	}
	if want != status {
		out.Subtasks[taskID] = want
	}
}

// causes are the causes the app shows. What the user blocked is no cause of an agent.
var causes = map[Cause]hubloov1.TaskBlockCause{
	CauseAsked:      hubloov1.TaskBlockCause_TASK_BLOCK_CAUSE_QUESTION,
	CausePermission: hubloov1.TaskBlockCause_TASK_BLOCK_CAUSE_PERMISSION,
	CauseFailed:     hubloov1.TaskBlockCause_TASK_BLOCK_CAUSE_FAILURE,
	CauseIdle:       hubloov1.TaskBlockCause_TASK_BLOCK_CAUSE_SILENCE,
	CauseUnproven:   hubloov1.TaskBlockCause_TASK_BLOCK_CAUSE_PROOF,
}

// BlockedAgents returns the agents that cannot go on without the user, by the task each blocks: that of a
// sub-task, or the task of the execution for the one that drives it and for its reviewers.
func (e *Execution) BlockedAgents() map[string][]*hubloov1.TaskBlockedAgent {
	blocks := map[string][]*hubloov1.TaskBlockedAgent{}
	add := func(taskID, sessionID string, cause Cause) {
		if shown, ok := causes[cause]; ok && sessionID != "" {
			blocks[taskID] = append(blocks[taskID], &hubloov1.TaskBlockedAgent{Cause: shown, SessionId: sessionID})
		}
	}
	if e.State == ended {
		return blocks
	}
	add(e.TaskID, e.SessionID, e.Blocked)
	for _, p := range e.Parts {
		if p.State == PartStarted {
			add(p.TaskID, p.SessionID, p.Blocked)
		}
	}
	for _, r := range e.Reviews {
		add(e.TaskID, r.SessionID, r.Blocked)
	}
	return blocks
}

// know adds the pull requests of the task the execution does not know yet.
func (e *Execution) know(pulls []*hubloov1.TaskPullRequest) {
	for _, pull := range pulls {
		if e.Review(pull.GetUrl()) == nil {
			e.Reviews = append(e.Reviews, &Review{URL: pull.GetUrl(), Repository: pull.GetRepository()})
		}
	}
}

// tell gathers what the driver does not know of the sub-tasks yet, once it had its first message.
func (e *Execution) tell(v View, out *Outcome) {
	if !e.Briefed {
		return
	}
	ready := e.Ready(v.Tree)
	for _, p := range e.Parts {
		fact := p.fact(slices.Contains(ready, p.TaskID))
		if fact == FactNone || fact == p.Told {
			continue
		}
		p.Told = fact
		if e.Mode == inChat && (fact == FactStarted || fact == FactBlocked || fact == FactFailed) {
			// The one chat does the sub-task itself.
			continue
		}
		out.News.Parts = append(out.News.Parts, PartNews{TaskID: p.TaskID, SessionID: p.SessionID, Fact: fact})
	}
}

// fact is what there is to tell of the sub-task now; FactNone when the driver has nothing to do with
// it.
func (p *Part) fact(ready bool) Fact {
	switch p.State {
	case PartWaiting:
		if ready {
			return FactReady
		}
	case PartHeld:
		if p.Told != FactNone && p.Told != FactReady {
			return FactHeld
		}
	case PartStarted:
		switch p.Blocked {
		case CauseAsked, CausePermission, CauseStopped:
			return FactBlocked
		case CauseFailed:
			return FactFailed
		case CauseNone:
			return FactStarted
		case CauseIdle, CauseUnproven:
		}
	case PartFinished:
		return FactFinished
	case PartMerged:
		return FactMerged
	}
	return FactNone
}

// settle returns the status of the task: blocked while a sub-task or an agent is, else running, then
// in review once everything the execution took in is done, every pull request reviewed and every
// criterion of the task proven. It ends the execution then, or once only sub-tasks it did not take in
// are left, the task going back to do.
func (e *Execution) settle(v View, it *hubloov1.Task, subtasks []*hubloov1.Task, out *Outcome) hubloov1.TaskStatus {
	stuck, works, busy := e.reviewing(v, out)
	left, inHand := false, false
	for _, sub := range subtasks {
		status, p := out.status(sub), e.Part(sub.GetId())
		stuck = stuck || status == blocked
		switch {
		case p != nil && (p.State == PartStarted || p.State == PartFinished):
			busy = true
			works = works || p.State == PartStarted && p.Blocked == CauseNone
			inHand = inHand || p.State == PartStarted && p.SessionID == e.SessionID
		case status == todo:
			busy = busy || e.CanStart(v.Tree, sub.GetId())
			left = true
		case status != done:
			// Somebody does it by hand.
			busy, works = true, true
		}
	}
	// The driver has nothing to do while the site of another project is prepared.
	works = works || len(e.Unplaced(v.Tree)) > 0
	for _, p := range e.Parts {
		// One asked for changes works on a sub-task that is finished, or merged, already.
		works = works || p.SessionID != "" && p.SessionID != e.SessionID && v.cause(p.SessionID, CauseNone, running, out) == CauseNone
	}
	was := e.Blocked
	e.Blocked = CauseNone
	if e.SessionID != "" && !inHand {
		e.Blocked = v.cause(e.SessionID, was, it.GetStatus(), out)
	}
	if e.Blocked == CauseIdle && (works || !out.News.Empty() || !e.Briefed || e.State == paused) {
		// The driver rests while the others work: it waits for nobody.
		e.Blocked = CauseNone
	}
	switch {
	case stuck, e.Blocked == CauseAsked, e.Blocked == CausePermission:
		return blocked
	case !busy && (e.State != paused || !left):
		return e.finish(it, was, left, out)
	case e.Blocked != CauseNone:
		return blocked
	}
	return running
}

// reviewing reads the reviews: whether a reviewer cannot go on, whether one works, and whether a pull
// request still has to be approved.
func (e *Execution) reviewing(v View, out *Outcome) (stuck, works, busy bool) {
	for _, r := range e.Reviews {
		r.Blocked = CauseNone
		if r.State == ReviewApproved || r.Merged {
			continue
		}
		busy = true
		if r.State != ReviewAsked || r.SessionID == "" {
			works = works || r.State == ReviewAsked
			continue
		}
		if _, there := v.Agents[r.SessionID]; !there {
			// The user deleted its chat: another reviewer has to read it.
			r.State, r.SessionID = ReviewNone, ""
			continue
		}
		r.Blocked = v.cause(r.SessionID, CauseNone, running, out)
		cannot := r.Blocked != CauseNone
		stuck, works = stuck || cannot, works || !cannot
	}
	return stuck, works, busy
}

// finish ends an execution with nothing left to do, unless a criterion of the task has no proof: the
// task is then blocked, and the driver told which.
func (e *Execution) finish(it *hubloov1.Task, was Cause, left bool, out *Outcome) hubloov1.TaskStatus {
	if !left {
		var unproven []string
		for _, c := range it.GetCriteria() {
			if !c.GetDone() {
				unproven = append(unproven, c.GetText())
			}
		}
		if len(unproven) > 0 {
			e.Blocked = CauseUnproven
			if was != CauseUnproven {
				out.News.Unproven = unproven
			}
			return blocked
		}
	}
	e.State, e.Blocked = ended, CauseNone
	out.News.Over = true
	if left {
		return todo
	}
	return review
}
