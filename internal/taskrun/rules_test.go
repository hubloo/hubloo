package taskrun_test

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskrun"
)

const (
	todo    = hubloov1.TaskStatus_TASK_STATUS_TODO
	running = hubloov1.TaskStatus_TASK_STATUS_RUNNING
	blocked = hubloov1.TaskStatus_TASK_STATUS_BLOCKED
	review  = hubloov1.TaskStatus_TASK_STATUS_REVIEW
	done    = hubloov1.TaskStatus_TASK_STATUS_DONE

	goes   = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_RUNNING
	paused = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_PAUSED
	ended  = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_ENDED

	agents = hubloov1.TaskExecutionMode_TASK_EXECUTION_MODE_AGENTS
	chat   = hubloov1.TaskExecutionMode_TASK_EXECUTION_MODE_CHAT

	working = hubloov1.SessionState_SESSION_STATE_WORKING
	waiting = hubloov1.SessionState_SESSION_STATE_WAITING
	failed  = hubloov1.SessionState_SESSION_STATE_FAILED
)

var now = time.Date(2026, 12, 22, 10, 0, 0, 0, time.UTC)

const pull = "https://github.com/acme/api/pull/7"

// sub is a sub-task of the task tsk of the tests.
func sub(id string, status hubloov1.TaskStatus, waits ...string) *hubloov1.Task {
	return &hubloov1.Task{Id: id, ParentId: "tsk", Status: status, WaitsForIds: waits}
}

// tree holds the task tsk, running, over subtasks.
func tree(subtasks ...*hubloov1.Task) *task.Tree {
	return task.NewTree(append([]*hubloov1.Task{{Id: "tsk", Status: running}}, subtasks...))
}

// started is an execution under way whose driver ses_o had its first message.
func started(parts ...*taskrun.Part) *taskrun.Execution {
	return &taskrun.Execution{TaskID: "tsk", Mode: agents, State: goes, SessionID: "ses_o", Briefed: true, Parts: parts}
}

// part is a sub-task done by the session ses_<id>.
func part(id string, state taskrun.PartState, told taskrun.Fact) *taskrun.Part {
	p := &taskrun.Part{TaskID: id, State: state, Told: told}
	if state != taskrun.PartWaiting {
		p.SessionID = "ses_" + id
	}
	return p
}

// view shows t, the sessions of e resting unless sessions says otherwise.
func view(t *task.Tree, e *taskrun.Execution, sessions map[string]taskrun.Agent) taskrun.View {
	v := taskrun.View{Tree: t, Agents: map[string]taskrun.Agent{}, Now: now}
	for _, id := range e.Sessions() {
		v.Agents[id] = taskrun.Agent{State: waiting}
	}
	for id, a := range sessions {
		v.Agents[id] = a
	}
	return v
}

func TestWhatIsReady(t *testing.T) {
	for name, c := range map[string]struct {
		tree  *task.Tree
		parts []*taskrun.Part
		state hubloov1.TaskExecutionState
		want  []string
	}{
		"those that wait for nothing": {
			tree:  tree(sub("a", todo), sub("b", todo), sub("c", todo, "a")),
			parts: []*taskrun.Part{part("a", taskrun.PartWaiting, 0), part("b", taskrun.PartWaiting, 0), part("c", taskrun.PartWaiting, 0)},
			want:  []string{"a", "b"},
		},
		"those whose waits are over": {
			tree:  tree(sub("a", done), sub("b", running), sub("c", todo, "a"), sub("d", todo, "a", "b")),
			parts: []*taskrun.Part{part("a", taskrun.PartMerged, 0), part("c", taskrun.PartWaiting, 0), part("d", taskrun.PartWaiting, 0)},
			want:  []string{"c"},
		},
		"never one added since": {tree: tree(sub("a", todo)), want: nil},
		"never one put back to do": {
			tree: tree(sub("a", todo)), parts: []*taskrun.Part{part("a", taskrun.PartHeld, 0)}, want: nil,
		},
		"never one taken by hand": {
			tree: tree(sub("a", running)), parts: []*taskrun.Part{part("a", taskrun.PartWaiting, 0)}, want: nil,
		},
		"never one cut further": {
			tree:  tree(sub("a", todo), &hubloov1.Task{Id: "a1", ParentId: "a", Status: todo}),
			parts: []*taskrun.Part{part("a", taskrun.PartWaiting, 0)}, want: nil,
		},
		"nothing while it is paused": {
			tree: tree(sub("a", todo)), parts: []*taskrun.Part{part("a", taskrun.PartWaiting, 0)}, state: paused, want: nil,
		},
	} {
		t.Run(name, func(t *testing.T) {
			e := started(c.parts...)
			if c.state != 0 {
				e.State = c.state
			}
			assert.Equal(t, c.want, e.Ready(c.tree))
		})
	}
}

func TestTheDriverRestsWhileAnAgentMakesTheChangesAskedOfIt(t *testing.T) {
	for name, state := range map[string]taskrun.PartState{"finished": taskrun.PartFinished, "merged": taskrun.PartMerged} {
		t.Run(name, func(t *testing.T) {
			status := running
			if state == taskrun.PartMerged {
				status = done
			}
			e := started(part("a", state, taskrun.FactFinished))
			if state == taskrun.PartMerged {
				e.Part("a").Told = taskrun.FactMerged
			}
			e.Reviews = []*taskrun.Review{{URL: pull, SessionID: "ses_r", State: taskrun.ReviewChanges}}
			it := tree(sub("a", status))

			assert.Equal(t, running, e.Clone().Advance(view(it, e, map[string]taskrun.Agent{"ses_a": {State: working}})).Status)
			assert.Equal(t, running, e.Clone().Advance(view(it, e, map[string]taskrun.Agent{"ses_a": {State: waiting, Awaits: true}})).Status)
			assert.Equal(t, blocked, e.Advance(view(it, e, nil)).Status, "once it rests, nobody goes on")
		})
	}
}

func TestASubtaskOfANewProjectWaitsForItsSite(t *testing.T) {
	about := func(id, path string) *hubloov1.Task {
		it := sub(id, todo)
		it.Folders = []*hubloov1.TaskFolder{{Name: id, Path: path, Remote: "github.com/acme" + path}}
		return it
	}
	it := tree(about("a", "/api"), about("b", "/app"), about("c", "/app"), sub("d", todo))
	e := started(part("a", taskrun.PartWaiting, 0), part("b", taskrun.PartWaiting, 0), part("c", taskrun.PartWaiting, 0), part("d", taskrun.PartWaiting, 0))
	assert.Empty(t, e.Unplaced(it), "the sites of the launch are prepared together")

	e.Sites = []taskrun.Site{{Project: "github.com/acme/api"}}

	unplaced := e.Unplaced(it)
	if assert.Len(t, unplaced, 1, "one for the two sub-tasks") {
		assert.Equal(t, "/app", unplaced[0].GetPath())
	}
	assert.Equal(t, []string{"a", "d"}, e.Ready(it))
	for _, id := range []string{"a", "d"} {
		e.Part(id).State, it.Task(id).Status = taskrun.PartMerged, done
	}
	assert.Equal(t, running, e.Clone().Advance(view(it, e, nil)).Status, "nobody waits for the user meanwhile")
	paused := e.Clone()
	paused.State = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_PAUSED
	assert.Empty(t, paused.Unplaced(it))

	e.Sites = append(e.Sites, taskrun.Site{Project: "github.com/acme/app"})
	assert.Empty(t, e.Unplaced(it))
	assert.Equal(t, []string{"b", "c"}, e.Ready(it))
}

func TestAnAgentWhoseWorkGoesOnInTheBackgroundWaitsForNobody(t *testing.T) {
	quiet := func(since time.Duration) taskrun.Agent {
		return taskrun.Agent{State: waiting, WorksBehind: true, Since: now.Add(-since)}
	}
	for name, c := range map[string]struct {
		agent  taskrun.Agent
		status hubloov1.TaskStatus
		was    taskrun.Cause
		want   hubloov1.TaskStatus
	}{
		"its tests run":                {quiet(time.Minute), running, taskrun.CauseNone, running},
		"a server it left runs":        {quiet(taskrun.Background), running, taskrun.CauseNone, blocked},
		"it asked a question":          {quiet(time.Minute), blocked, taskrun.CauseAsked, blocked},
		"it waits for a permission":    {taskrun.Agent{State: waiting, WorksBehind: true, Asks: true, Since: now}, running, taskrun.CauseNone, blocked},
		"nothing runs for it any more": {taskrun.Agent{State: waiting, Since: now.Add(-time.Minute)}, running, taskrun.CauseNone, blocked},
	} {
		t.Run(name, func(t *testing.T) {
			a := part("a", taskrun.PartStarted, taskrun.FactStarted)
			a.Blocked = c.was
			e := started(a)

			out := e.Advance(view(tree(sub("a", c.status)), e, map[string]taskrun.Agent{"ses_a": c.agent}))

			assert.Equal(t, c.want, out.Status)
			if c.want != c.status {
				assert.Equal(t, c.want, out.Subtasks["a"])
			} else {
				assert.Empty(t, out.Subtasks)
			}
			assert.True(t, out.Soon || c.want == blocked, "its end is looked for")
		})
	}
	e := started(part("a", taskrun.PartFinished, taskrun.FactFinished))
	out := e.Advance(view(tree(sub("a", running)), e, map[string]taskrun.Agent{"ses_o": quiet(time.Minute)}))
	assert.Equal(t, running, out.Status, "the driver waits for its own work too")
}

func TestALaunchTakesInWhatIsToDoAndAResumeWhatWasHeld(t *testing.T) {
	e := &taskrun.Execution{TaskID: "tsk", State: paused, Parts: []*taskrun.Part{
		part("held", taskrun.PartHeld, taskrun.FactHeld), part("ready", taskrun.PartWaiting, taskrun.FactReady),
		part("over", taskrun.PartMerged, taskrun.FactMerged),
	}}

	e.TakeIn([]*hubloov1.Task{sub("held", todo), sub("ready", todo), sub("over", done), sub("new", todo), sub("hand", running)})

	assert.Equal(t, goes, e.State)
	assert.Equal(t, &taskrun.Part{TaskID: "held", State: taskrun.PartWaiting, SessionID: "ses_held"}, e.Part("held"))
	assert.Equal(t, taskrun.FactNone, e.Part("ready").Told, "what is ready is told again")
	assert.Equal(t, taskrun.PartMerged, e.Part("over").State)
	assert.Equal(t, taskrun.PartWaiting, e.Part("new").State)
	assert.Nil(t, e.Part("hand"), "one taken by hand is left alone")
}

func TestWhatMayStillStart(t *testing.T) {
	e := started(part("a", taskrun.PartHeld, 0), part("b", taskrun.PartWaiting, 0), part("c", taskrun.PartWaiting, 0), part("d", taskrun.PartWaiting, 0))
	it := tree(sub("a", todo), sub("b", todo, "a"), sub("c", todo, "hand"), sub("d", todo, "c"), sub("hand", running), sub("e", todo))

	assert.False(t, e.CanStart(it, "a"), "held")
	assert.False(t, e.CanStart(it, "b"), "waits for one held")
	assert.True(t, e.CanStart(it, "c"), "waits for one done by hand")
	assert.True(t, e.CanStart(it, "d"), "waits for one that may start")
	assert.False(t, e.CanStart(it, "e"), "not taken in")
}

// advance is a state of the sub-tasks and of their agents, and what follows.
type advance struct {
	tree     *task.Tree
	exec     *taskrun.Execution
	sessions map[string]taskrun.Agent
	chats    map[string]string
	status   hubloov1.TaskStatus
	subtasks map[string]hubloov1.TaskStatus
	news     []taskrun.PartNews
	unproven []string
	over     bool
	soon     bool
	after    func(t *testing.T, e *taskrun.Execution)
}

func (c advance) run(t *testing.T) {
	t.Helper()
	v := view(c.tree, c.exec, c.sessions)
	v.Chats = c.chats
	out := c.exec.Advance(v)
	assert.Equal(t, c.status, out.Status)
	if c.subtasks == nil {
		c.subtasks = map[string]hubloov1.TaskStatus{}
	}
	assert.Equal(t, c.subtasks, out.Subtasks)
	assert.Equal(t, taskrun.News{Parts: c.news, Unproven: c.unproven, Over: c.over}, out.News)
	assert.Equal(t, c.over, c.exec.State == ended)
	assert.Equal(t, c.soon, out.Soon)
	if c.after != nil {
		c.after(t, c.exec)
	}
	again := c.exec.Advance(v)
	assert.True(t, again.News.Empty(), "told twice: %v", again.News)
}

// reviewed adds the pull request of the task to a tree, and its review to an execution.
func reviewed(it *task.Tree, e *taskrun.Execution, state taskrun.ReviewState) (*task.Tree, *taskrun.Execution) {
	it.Task("tsk").PullRequests = []*hubloov1.TaskPullRequest{{Url: pull, Repository: "acme/api"}}
	r := &taskrun.Review{URL: pull, Repository: "acme/api", State: state}
	if state != taskrun.ReviewNone {
		r.SessionID = "ses_r"
	}
	e.Reviews = []*taskrun.Review{r}
	return it, e
}

func TestTheAgentsOfAnExecution(t *testing.T) {
	works := taskrun.Agent{State: working}
	for name, c := range map[string]advance{
		"the driver is told what is ready": {
			tree: tree(sub("a", todo), sub("b", todo, "a")), exec: started(part("a", taskrun.PartWaiting, 0), part("b", taskrun.PartWaiting, 0)),
			status: running, news: []taskrun.PartNews{{TaskID: "a", Fact: taskrun.FactReady}},
		},
		"nothing is told before its first message": {
			tree: tree(sub("a", todo)), exec: func() *taskrun.Execution {
				e := started(part("a", taskrun.PartWaiting, 0))
				e.Briefed = false
				return e
			}(),
			status: running,
		},
		"an agent at work leaves the task running": {
			tree: tree(sub("a", running)), exec: started(part("a", taskrun.PartStarted, taskrun.FactStarted)),
			sessions: map[string]taskrun.Agent{"ses_a": works}, status: running,
		},
		"an agent that asks for a permission blocks its sub-task": {
			tree: tree(sub("a", running)), exec: started(part("a", taskrun.PartStarted, taskrun.FactStarted)),
			sessions: map[string]taskrun.Agent{"ses_a": {State: waiting, Asks: true}}, status: blocked,
			subtasks: map[string]hubloov1.TaskStatus{"a": blocked},
			news:     []taskrun.PartNews{{TaskID: "a", SessionID: "ses_a", Fact: taskrun.FactBlocked}},
		},
		"an agent that failed blocks its sub-task": {
			tree: tree(sub("a", running)), exec: started(part("a", taskrun.PartStarted, taskrun.FactStarted)),
			sessions: map[string]taskrun.Agent{"ses_a": {State: failed}}, status: blocked,
			subtasks: map[string]hubloov1.TaskStatus{"a": blocked},
			news:     []taskrun.PartNews{{TaskID: "a", SessionID: "ses_a", Fact: taskrun.FactFailed}},
		},
		"an agent that stops without a word waits for the user, which the driver need not know": {
			tree: tree(sub("a", running)), exec: started(part("a", taskrun.PartStarted, taskrun.FactStarted)),
			status: blocked, subtasks: map[string]hubloov1.TaskStatus{"a": blocked},
		},
		"an agent that works again unblocks its sub-task": {
			tree: tree(sub("a", blocked)), exec: func() *taskrun.Execution {
				e := started(part("a", taskrun.PartStarted, taskrun.FactFailed))
				e.Parts[0].Blocked = taskrun.CauseFailed
				return e
			}(),
			sessions: map[string]taskrun.Agent{"ses_a": works}, status: running,
			subtasks: map[string]hubloov1.TaskStatus{"a": running},
			news:     []taskrun.PartNews{{TaskID: "a", SessionID: "ses_a", Fact: taskrun.FactStarted}},
		},
		"a question waits for a message of the user": {
			tree: tree(sub("a", blocked)), exec: asked(),
			sessions: map[string]taskrun.Agent{"ses_a": works}, status: blocked,
		},
		"a message of the user answers the question": {
			tree: tree(sub("a", running)), exec: asked(), sessions: map[string]taskrun.Agent{"ses_a": works}, status: running, soon: true,
			news: []taskrun.PartNews{{TaskID: "a", SessionID: "ses_a", Fact: taskrun.FactStarted}},
		},
		"an agent between two turns is looked at again": {
			tree: tree(sub("a", running)), exec: started(part("a", taskrun.PartStarted, taskrun.FactStarted)),
			sessions: map[string]taskrun.Agent{"ses_a": {State: waiting, Since: now.Add(-time.Second)}}, status: running, soon: true,
		},
		"a sub-task put back to do is held": {
			tree: tree(sub("a", todo), sub("b", running)), exec: started(part("a", taskrun.PartStarted, taskrun.FactStarted), part("b", taskrun.PartStarted, taskrun.FactStarted)),
			sessions: map[string]taskrun.Agent{"ses_b": works}, status: running,
			news: []taskrun.PartNews{{TaskID: "a", SessionID: "ses_a", Fact: taskrun.FactHeld}},
			after: func(t *testing.T, e *taskrun.Execution) {
				t.Helper()
				assert.Equal(t, taskrun.PartHeld, e.Part("a").State)
			},
		},
		"a held sub-task its agent takes up again goes on": {
			tree: tree(sub("a", running)), exec: started(part("a", taskrun.PartHeld, taskrun.FactHeld)),
			sessions: map[string]taskrun.Agent{"ses_a": works}, status: running,
			news: []taskrun.PartNews{{TaskID: "a", SessionID: "ses_a", Fact: taskrun.FactStarted}},
		},
		"a sub-task taken by hand is left alone": {
			tree: tree(sub("a", running)), exec: started(part("a", taskrun.PartWaiting, taskrun.FactReady)), status: running,
			after: func(t *testing.T, e *taskrun.Execution) {
				t.Helper()
				assert.Nil(t, e.Part("a"))
			},
		},
		"a sub-task the user finished has its work gathered": {
			tree: tree(sub("a", done)), exec: started(part("a", taskrun.PartStarted, taskrun.FactStarted)), status: running,
			news: []taskrun.PartNews{{TaskID: "a", SessionID: "ses_a", Fact: taskrun.FactFinished}},
		},
		"a sub-task done by hand in a chat has its work gathered": {
			tree: tree(sub("a", done), sub("b", done)), exec: started(), chats: map[string]string{"a": "ses_c"}, status: running,
			news: []taskrun.PartNews{{TaskID: "a", SessionID: "ses_c", Fact: taskrun.FactFinished}},
		},
		"a sub-task the user put in review stays there": {
			tree: tree(sub("a", review)), exec: started(part("a", taskrun.PartStarted, taskrun.FactStarted)), status: running,
		},
		"a sub-task whose chat was deleted goes back to do": {
			tree: tree(sub("a", running), sub("b", running)), exec: started(part("a", taskrun.PartStarted, taskrun.FactStarted), part("b", taskrun.PartStarted, taskrun.FactStarted)),
			sessions: map[string]taskrun.Agent{"ses_b": works}, status: running,
			subtasks: map[string]hubloov1.TaskStatus{"a": todo},
			news:     []taskrun.PartNews{{TaskID: "a", Fact: taskrun.FactHeld}},
		},
	} {
		t.Run(name, func(t *testing.T) {
			if name == "a sub-task whose chat was deleted goes back to do" {
				v := view(c.tree, c.exec, c.sessions)
				delete(v.Agents, "ses_a")
				out := c.exec.Advance(v)
				assert.Equal(t, c.status, out.Status)
				assert.Equal(t, c.subtasks, out.Subtasks)
				assert.Equal(t, c.news, out.News.Parts)
				return
			}
			c.run(t)
		})
	}
}

func TestTheAgentsThatBlockATask(t *testing.T) {
	e := started(
		part("asks", taskrun.PartStarted, 0), part("stopped", taskrun.PartStarted, 0), part("works", taskrun.PartStarted, 0),
		part("merged", taskrun.PartMerged, 0),
	)
	e.Part("asks").Blocked, e.Part("stopped").Blocked = taskrun.CauseAsked, taskrun.CauseStopped
	e.Part("merged").Blocked = taskrun.CauseIdle
	e.Blocked = taskrun.CauseUnproven
	e.Reviews = []*taskrun.Review{{SessionID: "ses_r", Blocked: taskrun.CauseFailed}, {SessionID: "ses_s"}}

	blocks := e.BlockedAgents()

	assert.Len(t, blocks, 2, "what the user blocked asks for nothing")
	assert.Equal(t, []*hubloov1.TaskBlockedAgent{
		{Cause: hubloov1.TaskBlockCause_TASK_BLOCK_CAUSE_QUESTION, SessionId: "ses_asks"},
	}, blocks["asks"])
	assert.Equal(t, []*hubloov1.TaskBlockedAgent{
		{Cause: hubloov1.TaskBlockCause_TASK_BLOCK_CAUSE_PROOF, SessionId: e.SessionID},
		{Cause: hubloov1.TaskBlockCause_TASK_BLOCK_CAUSE_FAILURE, SessionId: "ses_r"},
	}, blocks[e.TaskID])

	e.State = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_ENDED
	assert.Empty(t, e.BlockedAgents())
}

func TestAReviewerThatCannotGoOnSaysWhy(t *testing.T) {
	e := started(part("a", taskrun.PartMerged, taskrun.FactMerged))
	e.Reviews = []*taskrun.Review{{SessionID: "ses_r", State: taskrun.ReviewAsked}}
	tasks := tree(sub("a", done))
	v := view(tasks, e, map[string]taskrun.Agent{"ses_r": {State: waiting, Asks: true}})

	assert.Equal(t, blocked, e.Advance(v).Status)
	assert.Equal(t, taskrun.CausePermission, e.Reviews[0].Blocked)

	v.Agents["ses_r"] = taskrun.Agent{State: working}
	assert.Equal(t, running, e.Advance(v).Status)
	assert.Equal(t, taskrun.CauseNone, e.Reviews[0].Blocked)
}

// asked is an execution whose one agent asked a question.
func asked() *taskrun.Execution {
	e := started(part("a", taskrun.PartStarted, taskrun.FactBlocked))
	e.Parts[0].Blocked = taskrun.CauseAsked
	return e
}

func TestTheEndOfAnExecution(t *testing.T) {
	merged := func(ids ...string) *taskrun.Execution {
		e := started()
		for _, id := range ids {
			e.Parts = append(e.Parts, part(id, taskrun.PartMerged, taskrun.FactMerged))
		}
		return e
	}
	withCriterion := func(it *task.Tree, met bool) *task.Tree {
		it.Task("tsk").Criteria = []*hubloov1.TaskCriterion{{Text: "It works", Done: met}}
		return it
	}
	busy := map[string]taskrun.Agent{"ses_o": {State: working}}
	pending := func(state taskrun.ReviewState) advance {
		it, e := reviewed(tree(sub("a", done)), merged("a"), state)
		return advance{tree: it, exec: e, sessions: map[string]taskrun.Agent{"ses_o": {State: working}, "ses_r": {State: working}}, status: running}
	}
	approved, approvedExec := reviewed(tree(sub("a", done)), merged("a"), taskrun.ReviewApproved)
	stuckTree, stuckExec := reviewed(tree(sub("a", done)), merged("a"), taskrun.ReviewAsked)
	mergedTree, mergedExec := reviewed(tree(sub("a", done)), merged("a"), taskrun.ReviewNone)
	mergedExec.Reviews[0].Merged = true
	goneTree, goneExec := reviewed(tree(sub("a", done)), merged("a"), taskrun.ReviewNone)
	goneExec.Reviews = nil
	pausedLeft, pausedDone := merged("a"), merged("a")
	pausedLeft.State, pausedDone.State = paused, paused

	for name, c := range map[string]advance{
		"in review once everything is done":          {tree: tree(sub("a", done)), exec: merged("a"), status: review, over: true},
		"running while a pull request has no review": pending(taskrun.ReviewNone),
		"running while a reviewer reads":             pending(taskrun.ReviewAsked),
		"running while changes are asked":            pending(taskrun.ReviewChanges),
		"in review once each pull request is approved": {
			tree: approved, exec: approvedExec, status: review, over: true,
		},
		"in review once the pull request is merged": {tree: mergedTree, exec: mergedExec, status: review, over: true},
		"a pull request just recorded has to be reviewed": {
			tree: goneTree, exec: goneExec, sessions: busy, status: running,
			after: func(t *testing.T, e *taskrun.Execution) {
				t.Helper()
				assert.Equal(t, []*taskrun.Review{{URL: pull, Repository: "acme/api"}}, e.Reviews)
			},
		},
		"blocked when a reviewer cannot go on": {
			tree: stuckTree, exec: stuckExec, sessions: map[string]taskrun.Agent{"ses_r": {State: failed}}, status: blocked,
		},
		"blocked by a criterion without proof, said once": {
			tree: withCriterion(tree(sub("a", done)), false), exec: merged("a"), status: blocked, unproven: []string{"It works"},
		},
		"in review once the criteria are met": {
			tree: withCriterion(tree(sub("a", done)), true), exec: merged("a"), status: review, over: true,
		},
		"to do again with sub-tasks added since": {
			tree: withCriterion(tree(sub("a", done), sub("new", todo)), false), exec: merged("a"), status: todo, over: true,
		},
		"to do again when what is left waits for one held": {
			tree: tree(sub("a", done), sub("b", todo), sub("c", todo, "b")),
			exec: func() *taskrun.Execution {
				e := merged("a")
				e.Parts = append(e.Parts, part("b", taskrun.PartHeld, taskrun.FactHeld), part("c", taskrun.PartWaiting, 0))
				return e
			}(),
			status: todo, over: true,
		},
		"running while somebody does a sub-task by hand": {tree: tree(sub("a", done), sub("b", running)), exec: merged("a"), status: running},
		"running while it is paused with sub-tasks left": {tree: tree(sub("a", done), sub("b", todo)), exec: pausedLeft, status: running},
		"in review, even paused, with nothing left":      {tree: tree(sub("a", done)), exec: pausedDone, status: review, over: true},
		"blocked when the orchestrator rests with work left": {
			tree: tree(sub("a", running)), exec: started(part("a", taskrun.PartFinished, taskrun.FactFinished)), status: blocked,
		},
		"running when a message is on its way to the orchestrator": {
			tree: tree(sub("a", running)), exec: started(part("a", taskrun.PartFinished, taskrun.FactFinished)),
			sessions: map[string]taskrun.Agent{"ses_o": {State: waiting, Awaits: true}}, status: running,
		},
		"blocked when the orchestrator asks for a permission": {
			tree: tree(sub("a", running)), exec: started(part("a", taskrun.PartStarted, taskrun.FactStarted)),
			sessions: map[string]taskrun.Agent{"ses_a": {State: working}, "ses_o": {State: waiting, Asks: true}}, status: blocked,
		},
	} {
		t.Run(name, func(t *testing.T) { c.run(t) })
	}
}

func TestTheOneChatIsNotToldWhatItDoesItself(t *testing.T) {
	e := started(part("a", taskrun.PartStarted, taskrun.FactStarted), part("b", taskrun.PartWaiting, 0))
	e.Mode = chat
	e.Parts[0].SessionID = "ses_o"
	it := tree(sub("a", running), sub("b", todo, "a"))

	out := e.Advance(view(it, e, map[string]taskrun.Agent{"ses_o": {State: waiting, Asks: true}}))

	assert.Equal(t, blocked, out.Status)
	assert.Equal(t, map[string]hubloov1.TaskStatus{"a": blocked}, out.Subtasks)
	assert.True(t, out.News.Empty())
	assert.Equal(t, taskrun.CauseNone, e.Blocked, "the sub-task says why the chat waits")

	it.Task("a").Status = done
	out = e.Advance(view(it, e, map[string]taskrun.Agent{"ses_o": {State: working}}))

	assert.Equal(t, taskrun.PartMerged, e.Part("a").State, "what the user finished needs no merge")
	assert.Equal(t, []taskrun.PartNews{{TaskID: "a", SessionID: "ses_o", Fact: taskrun.FactMerged}, {TaskID: "b", Fact: taskrun.FactReady}}, out.News.Parts)
}

func TestAnExecutionWithoutItsDriverEnds(t *testing.T) {
	e := started(part("a", taskrun.PartStarted, taskrun.FactStarted), part("b", taskrun.PartFinished, taskrun.FactFinished))
	v := view(tree(sub("a", running), sub("b", done)), e, nil)
	delete(v.Agents, "ses_o")

	out := e.Advance(v)

	assert.Equal(t, ended, e.State)
	assert.Equal(t, todo, out.Status)
	assert.Equal(t, map[string]hubloov1.TaskStatus{"a": todo}, out.Subtasks, "one done stays done")
	assert.Equal(t, running, e.Advance(v).Status, "an execution that ended moves nothing")
}

func TestAPullRequestThatChangedIsReviewedAgain(t *testing.T) {
	e := started()
	e.Reviews = []*taskrun.Review{
		{URL: "1", Repository: "acme/api", State: taskrun.ReviewApproved, Merged: true},
		{URL: "2", Repository: "acme/api", State: taskrun.ReviewApproved, SessionID: "ses_r"},
		{URL: "3", Repository: "acme/app", State: taskrun.ReviewApproved},
		{URL: "4", Repository: "acme/api", State: taskrun.ReviewChanges},
	}

	e.Changed("acme/api")

	assert.Equal(t, taskrun.ReviewApproved, e.Review("1").State, "one merged is over")
	assert.Equal(t, taskrun.ReviewNone, e.Review("2").State)
	assert.Equal(t, taskrun.ReviewApproved, e.Review("3").State)
	assert.Equal(t, taskrun.ReviewChanges, e.Review("4").State)
	assert.Nil(t, e.Review("5"))
	assert.Equal(t, []string{"ses_o", "ses_r"}, e.Sessions())
}

func TestTheProjectsOfATask(t *testing.T) {
	folder := func(path, remote string) *hubloov1.TaskFolder {
		return &hubloov1.TaskFolder{Path: path, Remote: remote}
	}
	it := &hubloov1.Task{Folders: []*hubloov1.TaskFolder{folder("/work/api", "github.com/acme/api")}}
	subtasks := []*hubloov1.Task{
		{Folders: []*hubloov1.TaskFolder{folder("/work/api/routes", "github.com/acme/api")}},
		{Folders: []*hubloov1.TaskFolder{folder("/work/notes", "")}},
	}

	folders := taskrun.Folders(it, subtasks)

	assert.Equal(t, []*hubloov1.TaskFolder{it.GetFolders()[0], subtasks[1].GetFolders()[0]}, folders)
	e := &taskrun.Execution{Sites: []taskrun.Site{{Project: "github.com/acme/api"}}}
	site, known := e.Site(taskrun.Project(folders[0]))
	assert.True(t, known)
	assert.True(t, site.Shared())
	_, known = e.Site(taskrun.Project(folders[1]))
	assert.False(t, known)
}
