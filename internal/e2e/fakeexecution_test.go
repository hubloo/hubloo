package e2e_test

// The fake agents of an execution stand in for the agents of a task: the fake runner plays the one its
// tools tell, the orchestrator, the agent of a sub-task or a reviewer. Each does what the messages of the
// service ask, as they read, and nothing else: an agent never told something never does it.
//
// The agent of a sub-task whose title starts with slowWork works until the file finishGate is in its
// folder; that of one whose title starts with asksFirst asks the user a question before it does anything.
// Asked by the service to go on with a turn a restart cut short, it works until finishGate too.

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
)

const (
	slowWork   = "Slow"
	asksFirst  = "Asks"
	finishGate = "finish-gate"
	// asked is the question of the agent whose sub-task starts with asksFirst.
	asked = "Which name does the route take?"
)

var (
	// tasksNamed are the identifiers of the tasks a line of the service names.
	tasksNamed = regexp.MustCompile(`\((tsk_\w+)\)`)
	// finishedLine is the sub-task a line says is finished, and the repository of its branch.
	finishedLine = regexp.MustCompile(`(?m)^“[^”]*” \((tsk_\w+)\) is finished(?: on the branch \S+ of (\S+))?: `)
	// unproven are the criteria finish_subtask says are not met.
	unproven = regexp.MustCompile(`\((crt_\w+)\)`)
	artefact = regexp.MustCompile(`art_\w+`)
)

// execute plays an agent of an execution for a message, and tells whether the agent is one.
func (a *fakeAgent) execute(send *runnerv1.Send) bool {
	has := func(name string) bool {
		return slices.ContainsFunc(a.start.GetTools(), func(d *runnerv1.ToolDefinition) bool { return d.GetName() == name })
	}
	said := "Done."
	switch {
	case has("start_subtasks"):
		a.orchestrate(send.GetText())
	case has("finish_subtask"):
		said = a.work(send)
	case has("finish_review"):
		a.use("finish_review", map[string]any{"approved": true})
	default:
		return false
	}
	a.assistant(send.GetId(), map[string]any{"type": "text", "text": said})
	return true
}

// use calls a tool of hubloo and returns what it returned. The messages that come meanwhile wait in the
// queue of the agent.
func (a *fakeAgent) use(name string, input map[string]any) string {
	a.uses++
	invocation := fmt.Sprintf("inv_use_%d", a.uses)
	data, err := json.Marshal(input)
	if err != nil {
		fakeFail(err.Error())
	}
	fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_ToolInvocation{ToolInvocation: &runnerv1.ToolInvocation{
		InvocationId: invocation, Name: name, InputJson: string(data),
	}}})
	for {
		cmd := a.next()
		if result := cmd.GetToolResult(); result.GetInvocationId() == invocation {
			return result.GetOutputText()
		}
		a.enqueue(cmd.GetSend())
	}
}

// enqueue keeps a message that comes during a turn for the next one.
func (a *fakeAgent) enqueue(send *runnerv1.Send) {
	if send != nil {
		a.queued = append(a.queued, send)
		a.lifecycle(send.GetId(), "queued")
	}
}

// orchestrate does what a message of the service calls for, then what the tools answer.
func (a *fakeAgent) orchestrate(text string) {
	a.alone = a.alone || strings.Contains(text, "You do the sub-tasks yourself")
	for text != "" {
		said := text
		var answers []string
		if _, ready, found := strings.Cut(said, "Ready to start: "); found {
			ready, _, _ = strings.Cut(ready, "\n")
			var subtasks []map[string]any
			for _, named := range tasksNamed.FindAllStringSubmatch(ready, -1) {
				subtasks = append(subtasks, map[string]any{"task_id": named[1]})
			}
			if a.alone {
				subtasks = subtasks[:1]
			}
			answers = append(answers, a.use("start_subtasks", map[string]any{"subtasks": subtasks}))
			if a.alone {
				answers = append(answers, a.gather(fmt.Sprint(subtasks[0]["task_id"]), "acme/api"))
			}
		}
		for _, line := range finishedLine.FindAllStringSubmatch(said, -1) {
			answers = append(answers, a.gather(line[1], line[2]))
		}
		if _, left, found := strings.Cut(said, "Nothing is left to gather for "); found {
			left, _, _ = strings.Cut(left, ": mark it ready")
			for _, url := range strings.Split(left, ", ") {
				a.use("start_review", map[string]any{"url": url})
			}
		}
		text = strings.Join(answers, "\n")
	}
}

// gather merges the work of a sub-task into the branch of the task, with the pull request of its
// repository, and returns what follows.
func (a *fakeAgent) gather(taskID, repository string) string {
	if repository != "" {
		a.use("record_pull_request", map[string]any{"url": "https://github.com/" + repository + "/pull/1", "title": "Share a ride"})
	}
	return a.use("mark_merged", map[string]any{"task_id": taskID})
}

// work does the sub-task a message asks for, proves its criteria, and returns the last words of the
// agent.
func (a *fakeAgent) work(send *runnerv1.Send) string {
	if strings.HasPrefix(send.GetText(), "Do the sub-task “"+asksFirst) {
		a.use("block_task", map[string]any{"reason": asked})
		return asked
	}
	if send.GetSynthetic() || strings.HasPrefix(send.GetText(), "Do the sub-task “"+slowWork) {
		a.workUntilGate()
	}
	said := a.use("finish_subtask", map[string]any{})
	for _, criterion := range unproven.FindAllStringSubmatch(said, -1) {
		proof := filepath.Join(a.start.GetCwd(), "proof.txt")
		if err := os.WriteFile(proof, []byte("It answers."), 0o600); err != nil {
			fakeFail(err.Error())
		}
		added := a.use("add_artefact", map[string]any{"path": proof})
		a.use("prove_criterion", map[string]any{"criterion_id": criterion[1], "artefact_id": artefact.FindString(added)})
	}
	if unproven.MatchString(said) {
		a.use("finish_subtask", map[string]any{})
	}
	return "Done."
}

// workUntilGate works until finishGate is in the folder of the agent, or until it is stopped, its turn
// then ending as an interrupted one.
func (a *fakeAgent) workUntilGate() {
	for {
		if _, err := os.Stat(filepath.Join(a.start.GetCwd(), finishGate)); err == nil {
			return
		}
		select {
		case cmd, ok := <-a.commands:
			if !ok || cmd.GetStop() != nil {
				a.interrupted()
			}
			a.enqueue(cmd.GetSend())
		case <-time.After(time.Millisecond):
		}
	}
}
