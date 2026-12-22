package e2e_test

// The fake runner stands in for hubloo-runner: it speaks the frames of the runner and plays a
// scripted agent in the messages of the Claude Agent SDK, without a model or the network. The test
// binary is the fake runner when it runs as hubloo-runner (see TestMain), so that no other
// executable is built.
//
// It writes each Start it receives to start-<n>.json in the folder of the session, and its
// environment to environ-<n>, NUL-separated, for the test to check what reached the runner. It names a new session with the identifier the service claimed for
// it. The first turn of a new session streams a text, names the session with set_title, then runs
// Bash once the user allows it; every other turn answers with a text that tells whether the agent
// was resumed, but for six: "Complete" completes the session with complete_session before its
// last words, "Ask" asks a question it waits an answer for until it stops, "Stream" streams a
// long answer word by word, at the pace of a model, its last word once the test saw the first,
// "Move" runs a cd into the worktree movedTo of its folder, as the runner tells once the call ends,
// "Delegate" starts a sub-agent in the background, which ends as the next turn starts, "Hold"
// starts working and goes on until it stops, its turn then ending as an interrupted one, and "Busy"
// works until an Interrupt, or a SendNow for a message waiting, ends its turn as an interrupted
// one, the messages sent meanwhile coming next in a turn of their own, together, as Claude Code
// takes its queue. It writes each Interrupt and SendNow to controls in the folder of the session.
// "Choose" asks the user chosenQuestion with ask_choice, waits for the answer and says what the
// tool returned. A message that starts with callText calls the tool of hubloo it names, offered or
// not, with the input after the name, and says what it returned. A message of the service, which asks the agent to go on with a turn a restart cut
// short, is answered with wentOn. The one that starts the brief of a task in briefLanguage calls
// read_task and says what it returned. Stop, or the end of stdin, ends the session as the runner does
// once the agent has stopped. The agents of the executions of the tasks have scripts of their own
// (fakeexecution_test.go).

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/tasktext"
	"github.com/hubloo/hubloo/pkg/kit/frame"
)

// briefLanguage is the language of the app whose user opens the brief of a task.
const briefLanguage = "fr"

// The script of the first turn of the fake agent.
const (
	bashCommand = "ls"
	bashOutput  = "README.md"
)

// The messages of the user that change the script of a turn, and the summary of a completion.
const (
	completeText = "Complete"
	askText      = "Ask"
	streamText   = "Stream"
	moveText     = "Move"
	delegateText = "Delegate"
	holdText     = "Hold"
	busyText     = "Busy"
	chooseText   = "Choose"
	callText     = "Call "
	summary      = "Completed by the fake agent."
)

// chosenQuestion is the question "Choose" asks the user, chosenOption the option the tests pick
// among chosenOptions, and chosenSaid what the agent says once the tool returned.
const (
	chosenQuestion = "Where should the site go?"
	chosenOption   = "Staging"
	chosenSaid     = "The tool returned: "
)

// chosenOptions are the labels of the options "Choose" offers.
var chosenOptions = []string{chosenOption, "Production"}

// What the agent says as it holds its turn, and as it goes on with a turn a restart cut short.
const (
	holding = "Working on it."
	wentOn  = "Went on with the turn."
)

// controls is the file, in the folder of the session, the fake runner writes each Interrupt and
// SendNow to, a line each: "interrupt" or "send-now", then the identifiers it names.
const controls = "controls"

// movedTo is the folder, in the folder of the session, the agent moves into to "Move".
const movedTo = ".worktrees/login"

// longAnswer is what the agent streams to "Stream", a word every wordPace, and longAnswerTokens the
// output the API counts for it. The agent writes its last word only once the test opened the gate,
// a file streamGate in the folder of the session, or fails after gateWait.
const (
	longAnswer = "Salut ! Comment puis-je t'aider aujourd'hui ? Je peux lire le code, lancer les tests, " +
		"corriger un bug ou ouvrir une pull request : dis-moi simplement ce dont tu as besoin."
	longAnswerTokens = 60
	wordPace         = 15 * time.Millisecond
	streamGate       = "stream-gate"
	gateWait         = 10 * time.Second
)

// The sub-agent "Delegate" starts in the background, and the call that starts it.
const (
	agentTask    = "Review the routes"
	agentCall    = "toolu_agent"
	agentTaskID  = "agent_1"
	agentLaunch  = "Async agent launched successfully.\nagentId: " + agentTaskID
	agentSummary = "Agent \"" + agentTask + "\" finished"
)

// deltas are the pieces of the text the first turn streams.
var deltas = []string{"Hello", " from", " the fake agent."}

type fakeAgent struct {
	start    *runnerv1.Start
	commands <-chan *runnerv1.Command
	session  string
	turns    int
	messages int
	// delegated tells that a sub-agent runs in the background.
	delegated bool
	// queued are the messages that came to an agent of an execution during a turn, uses counts its calls
	// of the tools, and alone tells that it does the sub-tasks itself (fakeexecution_test.go).
	queued []*runnerv1.Send
	uses   int
	alone  bool
}

// fakeRunnerMain is the main function of the fake runner.
func fakeRunnerMain() {
	if len(os.Args) > 1 && os.Args[1] == "--version" {
		_, _ = os.Stdout.WriteString("hubloo-runner e2e (claude code 2.1.300)\n")
		return
	}
	commands := make(chan *runnerv1.Command)
	go fakeRead(commands)
	first, ok := <-commands
	if !ok || first.GetStart() == nil {
		fakeFail("the first command is not Start")
	}
	start := first.GetStart()
	a := &fakeAgent{start: start, commands: commands, session: start.GetResume()}
	if a.session == "" {
		a.session = start.GetSessionId()
	}
	if a.session == "" {
		fakeFail("no session to resume and no identifier claimed for a new one")
	}
	fakeRecord(start)
	fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_Ready{Ready: &runnerv1.Ready{RunnerVersion: "e2e", ClaudeCodeVersion: "2.1.300"}}})
	for {
		if len(a.queued) > 0 {
			send := a.queued[0]
			a.queued = a.queued[1:]
			a.lifecycle(send.GetId(), "started")
			a.turn(send)
			continue
		}
		cmd := a.next()
		if send := cmd.GetSend(); send != nil {
			a.turn(send)
		}
	}
}

// next returns the next command; Stop and the end of stdin end the session.
func (a *fakeAgent) next() *runnerv1.Command {
	cmd, ok := <-a.commands
	if !ok || cmd.GetStop() != nil {
		fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "done"}}})
		fakeExit(0)
	}
	return cmd
}

// turn answers a message of the user.
func (a *fakeAgent) turn(send *runnerv1.Send) {
	a.turns++
	if a.turns == 1 {
		a.message(map[string]any{
			"type": "system", "subtype": "init", "session_id": a.session, "model": "claude-opus-e2e",
		})
	}
	if a.delegated {
		a.delegated = false
		a.message(map[string]any{
			"type": "system", "subtype": "task_notification", "task_id": agentTaskID, "tool_use_id": agentCall,
			"status": "completed", "output_file": "/tmp/" + agentTaskID + ".output", "summary": agentSummary,
		})
	}
	a.message(map[string]any{"type": "system", "subtype": "session_state_changed", "state": "running"})
	switch {
	case a.execute(send):
	case send.GetSynthetic():
		a.assistant(send.GetId(), map[string]any{"type": "text", "text": wentOn})
	case send.GetText() == holdText:
		a.assistant(send.GetId(), map[string]any{"type": "text", "text": holding})
		a.holdUntilStopped()
	case send.GetText() == busyText:
		a.busyTurn(send)
		return
	case send.GetText() == delegateText:
		a.delegateTurn(send)
	case send.GetText() == completeText:
		a.completeTurn(send)
	case send.GetText() == askText:
		a.askTurn()
	case send.GetText() == chooseText:
		a.chooseTurn(send)
	case send.GetText() == tasktext.Start(hubloov1.TaskStart_TASK_START_INTENTION, briefLanguage):
		a.callTurn(send, "read_task", `{}`)
	case strings.HasPrefix(send.GetText(), callText):
		name, input, _ := strings.Cut(strings.TrimPrefix(send.GetText(), callText), " ")
		a.callTurn(send, name, input)
	case send.GetText() == streamText:
		a.streamTurn(send)
	case send.GetText() == moveText:
		a.moveTurn(send)
	case len(send.GetImages()) > 0:
		a.assistant(send.GetId(), map[string]any{"type": "text", "text": sawImages(send.GetImages())})
	case a.turns == 1 && a.start.GetResume() == "":
		a.firstTurn(send)
	default:
		text := fmt.Sprintf("Answer %d.", a.turns)
		if a.start.GetResume() != "" {
			text += " Resumed " + a.start.GetResume() + "."
		}
		a.assistant(send.GetId(), map[string]any{"type": "text", "text": text})
	}
	a.message(map[string]any{
		"type": "result", "subtype": "success", "is_error": false, "duration_ms": 1200,
		"usage": map[string]any{"input_tokens": 10, "output_tokens": 20},
	})
	a.message(map[string]any{"type": "system", "subtype": "session_state_changed", "state": "idle"})
}

func (a *fakeAgent) firstTurn(send *runnerv1.Send) {
	a.stream("msg_text", deltas)
	a.assistantMessage("msg_text", send.GetId(), map[string]any{"type": "text", "text": strings.Join(deltas, "")})

	a.assistant("", map[string]any{
		"type": "tool_use", "id": "toolu_title", "name": "mcp__hubloo__set_title",
		"input": map[string]any{"title": title},
	})
	input, _ := json.Marshal(map[string]any{"title": title})
	fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_ToolInvocation{ToolInvocation: &runnerv1.ToolInvocation{
		InvocationId: "inv_1", Name: "set_title", InputJson: string(input),
	}}})
	result := a.await(func(cmd *runnerv1.Command) bool { return cmd.GetToolResult().GetInvocationId() == "inv_1" })
	a.toolResult("toolu_title", result.GetToolResult().GetOutputText(), result.GetToolResult().GetIsError())

	a.assistant("", map[string]any{
		"type": "tool_use", "id": "toolu_bash", "name": "Bash", "input": map[string]any{"command": bashCommand},
	})
	input, _ = json.Marshal(map[string]any{"command": bashCommand})
	fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_PermissionRequest{PermissionRequest: &runnerv1.PermissionRequest{
		RequestId: "per_1", ToolName: "Bash", InputJson: string(input), ToolUseId: "toolu_bash",
	}}})
	decision := a.await(func(cmd *runnerv1.Command) bool { return cmd.GetPermissionDecision().GetRequestId() == "per_1" })
	if decision.GetPermissionDecision().GetAllow() {
		a.toolResult("toolu_bash", bashOutput, false)
	} else {
		a.toolResult("toolu_bash", "refused by the user", true)
	}
}

// sawImages is what the fake agent answers a message with images: the type and the weight of each.
func sawImages(images []*runnerv1.Image) string {
	seen := make([]string, 0, len(images))
	for _, img := range images {
		seen = append(seen, fmt.Sprintf("%s of %d bytes", img.GetMediaType(), len(img.GetData())))
	}
	return "Saw " + strings.Join(seen, ", ") + "."
}

// completeTurn completes the session, then says its last words.
func (a *fakeAgent) completeTurn(send *runnerv1.Send) {
	a.assistant(send.GetId(), map[string]any{
		"type": "tool_use", "id": "toolu_complete", "name": "mcp__hubloo__complete_session",
		"input": map[string]any{"summary": summary},
	})
	input, _ := json.Marshal(map[string]any{"summary": summary})
	fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_ToolInvocation{ToolInvocation: &runnerv1.ToolInvocation{
		InvocationId: "inv_complete", Name: "complete_session", InputJson: string(input),
	}}})
	result := a.await(func(cmd *runnerv1.Command) bool { return cmd.GetToolResult().GetInvocationId() == "inv_complete" })
	a.toolResult("toolu_complete", result.GetToolResult().GetOutputText(), result.GetToolResult().GetIsError())
	a.assistant("", map[string]any{"type": "text", "text": "Done."})
}

// moveTurn runs a cd into movedTo, telling the folder the agent works in as the call ends: the
// hook of the runner runs before the agent gives the result of the call.
func (a *fakeAgent) moveTurn(send *runnerv1.Send) {
	command := "cd " + movedTo
	a.assistant(send.GetId(), map[string]any{
		"type": "tool_use", "id": "toolu_move", "name": "Bash", "input": map[string]any{"command": command},
	})
	fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_WorkingFolder{WorkingFolder: &runnerv1.WorkingFolder{
		Cwd: filepath.Join(a.start.GetCwd(), movedTo),
	}}})
	a.toolResult("toolu_move", "", false)
}

// delegateTurn starts a sub-agent in the background, which goes on once the turn ends.
func (a *fakeAgent) delegateTurn(send *runnerv1.Send) {
	a.assistant(send.GetId(), map[string]any{
		"type": "tool_use", "id": agentCall, "name": "Agent",
		"input": map[string]any{"description": agentTask, "prompt": "Review them.", "run_in_background": true},
	})
	a.message(map[string]any{
		"type": "system", "subtype": "task_started", "task_id": agentTaskID, "tool_use_id": agentCall,
		"description": agentTask, "subagent_type": "general-purpose", "task_type": "local_agent", "is_backgrounded": true,
	})
	a.message(map[string]any{
		"type": "user", "parent_tool_use_id": nil,
		"message": map[string]any{"role": "user", "content": []any{map[string]any{
			"type": "tool_result", "tool_use_id": agentCall, "content": agentLaunch,
		}}},
		"tool_use_result": map[string]any{
			"status": "async_launched", "isAsync": true, "agentId": agentTaskID, "description": agentTask,
			"prompt": "Review them.", "outputFile": "/tmp/" + agentTaskID + ".output",
		},
	})
	a.assistant("", map[string]any{"type": "text", "text": "The review runs in the background."})
	a.delegated = true
}

// streamTurn streams longAnswer word by word, then the message that holds it whole.
func (a *fakeAgent) streamTurn(send *runnerv1.Send) {
	words := strings.SplitAfter(longAnswer, " ")
	id := fmt.Sprintf("msg_stream_%d", a.turns)
	before := func(i int) {
		time.Sleep(wordPace)
		if i == len(words)-1 {
			a.awaitGate()
		}
	}
	a.streamWith(id, words, before, longAnswerTokens)
	a.assistantMessage(id, send.GetId(), map[string]any{"type": "text", "text": longAnswer})
}

// awaitGate waits for the test to open the gate of the stream.
func (a *fakeAgent) awaitGate() {
	deadline := time.Now().Add(gateWait)
	for time.Now().Before(deadline) {
		if _, err := os.Stat(filepath.Join(a.start.GetCwd(), streamGate)); err == nil {
			return
		}
		time.Sleep(time.Millisecond)
	}
	fakeFail("the gate of the stream never opened: no delta reached the stream before the last word")
}

// askTurn asks to run Bash and waits for an answer that never comes. Only a stop ends it, which
// drops the question and ends the turn as an interrupted one, as the runner does.
func (a *fakeAgent) askTurn() {
	a.assistant("", map[string]any{
		"type": "tool_use", "id": "toolu_ask", "name": "Bash", "input": map[string]any{"command": bashCommand},
	})
	input, _ := json.Marshal(map[string]any{"command": bashCommand})
	fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_PermissionRequest{PermissionRequest: &runnerv1.PermissionRequest{
		RequestId: "per_ask", ToolName: "Bash", InputJson: string(input), ToolUseId: "toolu_ask",
	}}})
	for {
		if cmd, ok := <-a.commands; ok && cmd.GetStop() == nil {
			continue
		}
		fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_PermissionCancelled{
			PermissionCancelled: &runnerv1.PermissionCancelled{RequestId: "per_ask"},
		}})
		a.interrupted()
	}
}

// chooseTurn asks the user a question with ask_choice, which returns once the user answered, and
// says what it returned. A Stop, or the end of stdin, while it waits ends the session as next does.
func (a *fakeAgent) chooseTurn(send *runnerv1.Send) {
	options := make([]map[string]any, 0, len(chosenOptions))
	for _, label := range chosenOptions {
		options = append(options, map[string]any{"label": label})
	}
	input, _ := json.Marshal(map[string]any{"question": chosenQuestion, "options": options})
	a.callTurn(send, "ask_choice", string(input))
}

// callTurn calls a tool of hubloo and says what it returned.
func (a *fakeAgent) callTurn(send *runnerv1.Send, name, input string) {
	call, invocation := fmt.Sprintf("toolu_call_%d", a.turns), fmt.Sprintf("inv_call_%d", a.turns)
	a.assistant("", map[string]any{"type": "tool_use", "id": call, "name": "mcp__hubloo__" + name, "input": json.RawMessage(input)})
	fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_ToolInvocation{ToolInvocation: &runnerv1.ToolInvocation{
		InvocationId: invocation, Name: name, InputJson: input,
	}}})
	result := a.await(func(cmd *runnerv1.Command) bool { return cmd.GetToolResult().GetInvocationId() == invocation }).GetToolResult()
	a.toolResult(call, result.GetOutputText(), result.GetIsError())
	a.assistant(send.GetId(), map[string]any{"type": "text", "text": chosenSaid + result.GetOutputText()})
}

// busyTurn works until an Interrupt, or a SendNow for a message waiting in its queue, ends its turn
// as an interrupted one; the messages sent meanwhile then come together in the next turn.
func (a *fakeAgent) busyTurn(send *runnerv1.Send) {
	a.assistant(send.GetId(), map[string]any{"type": "text", "text": holding})
	var queued []*runnerv1.Send
	waits := func(id string) bool {
		return slices.ContainsFunc(queued, func(q *runnerv1.Send) bool { return q.GetId() == id })
	}
	for stopped := false; !stopped; {
		cmd := a.next()
		switch {
		case cmd.GetSend() != nil:
			queued = append(queued, cmd.GetSend())
			a.lifecycle(cmd.GetSend().GetId(), "queued")
		case cmd.GetInterrupt() != nil:
			fakeControl(a.start, "interrupt", cmd.GetInterrupt().GetQueuedIds()...)
			stopped = true
		case cmd.GetSendNow() != nil:
			fakeControl(a.start, "send-now", cmd.GetSendNow().GetMessageId())
			stopped = waits(cmd.GetSendNow().GetMessageId())
		}
	}
	a.result(true, send.GetId())
	if len(queued) > 0 {
		ids := make([]string, 0, len(queued))
		texts := make([]string, 0, len(queued))
		for _, q := range queued {
			a.lifecycle(q.GetId(), "started")
			ids, texts = append(ids, q.GetId()), append(texts, q.GetText())
		}
		a.assistant(ids[0], map[string]any{"type": "text", "text": "Took " + strings.Join(texts, ", ") + "."})
		a.result(false, ids...)
	}
	a.message(map[string]any{"type": "system", "subtype": "session_state_changed", "state": "idle"})
}

// lifecycle says where the message of the user id stands in the queue, as Claude Code does.
func (a *fakeAgent) lifecycle(id, state string) {
	a.message(map[string]any{"type": "command_lifecycle", "command_uuid": id, "state": state})
}

// result ends a turn that took the messages of the user ids, as an interrupted one when stopped.
func (a *fakeAgent) result(stopped bool, ids ...string) {
	subtype := "success"
	if stopped {
		subtype = "error_during_execution"
	}
	a.message(map[string]any{
		"type": "result", "subtype": subtype, "is_error": stopped, "duration_ms": 1200,
		"usage": map[string]any{"input_tokens": 10, "output_tokens": 5}, "user_message_uuids": ids,
	})
}

// fakeControl appends a line to the controls of the folder of the session.
func fakeControl(start *runnerv1.Start, name string, ids ...string) {
	file, err := os.OpenFile(filepath.Join(start.GetCwd(), controls), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		fakeFail(err.Error())
	}
	_, err = file.WriteString(strings.Join(append([]string{name}, ids...), " ") + "\n")
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		fakeFail(err.Error())
	}
}

// holdUntilStopped works until the runner is stopped, then ends the turn as an interrupted one
// before it exits, as the runner does when the service stops.
func (a *fakeAgent) holdUntilStopped() {
	for {
		if cmd, ok := <-a.commands; ok && cmd.GetStop() == nil {
			continue
		}
		a.interrupted()
	}
}

// interrupted ends the turn under way as an interrupted one, then exits, as the runner does once
// the service stops it.
func (a *fakeAgent) interrupted() {
	a.message(map[string]any{
		"type": "result", "subtype": "error_during_execution", "is_error": true, "duration_ms": 1200,
		"usage": map[string]any{"input_tokens": 10, "output_tokens": 5},
	})
	fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "done"}}})
	fakeExit(0)
}

// await waits for the command match accepts, ignoring the others.
func (a *fakeAgent) await(match func(*runnerv1.Command) bool) *runnerv1.Command {
	for {
		if cmd := a.next(); match(cmd) {
			return cmd
		}
	}
}

// stream streams a text block of the message messageID, delta by delta.
func (a *fakeAgent) stream(messageID string, pieces []string) {
	a.streamWith(messageID, pieces, nil, 0)
}

// streamWith streams a text block of the message messageID, calling before, when given, ahead of
// each delta; the usage of the message counts outputTokens when not zero.
func (a *fakeAgent) streamWith(messageID string, pieces []string, before func(int), outputTokens int) {
	a.event(map[string]any{"type": "message_start", "message": map[string]any{
		"id": messageID, "type": "message", "role": "assistant", "content": []any{},
		"usage": map[string]any{"input_tokens": 10, "output_tokens": 1},
	}})
	a.event(map[string]any{"type": "content_block_start", "index": 0, "content_block": map[string]any{"type": "text", "text": ""}})
	for i, delta := range pieces {
		if before != nil {
			before(i)
		}
		a.event(map[string]any{"type": "content_block_delta", "index": 0, "delta": map[string]any{"type": "text_delta", "text": delta}})
	}
	a.event(map[string]any{"type": "content_block_stop", "index": 0})
	if outputTokens > 0 {
		a.event(map[string]any{
			"type": "message_delta", "delta": map[string]any{"stop_reason": "end_turn"},
			"usage": map[string]any{"output_tokens": outputTokens},
		})
	}
	a.event(map[string]any{"type": "message_stop"})
}

func (a *fakeAgent) event(ev map[string]any) {
	a.message(map[string]any{"type": "stream_event", "event": ev, "parent_tool_use_id": nil})
}

// assistant writes a message of the agent holding block, stamped with the message of the user it
// answers when there is one.
func (a *fakeAgent) assistant(stamp string, block map[string]any) {
	a.assistantMessage(fmt.Sprintf("msg_%d", a.messages+1), stamp, block)
}

func (a *fakeAgent) assistantMessage(messageID, stamp string, block map[string]any) {
	msg := map[string]any{
		"type": "assistant", "parent_tool_use_id": nil,
		"message": map[string]any{
			"id": messageID, "type": "message", "role": "assistant", "content": []any{block},
			"usage": map[string]any{"input_tokens": 10, "output_tokens": 5},
		},
	}
	if stamp != "" {
		msg["user_message_uuid"] = stamp
	}
	a.message(msg)
}

func (a *fakeAgent) toolResult(toolUseID, output string, isError bool) {
	a.message(map[string]any{
		"type": "user", "parent_tool_use_id": nil,
		"message": map[string]any{"role": "user", "content": []any{map[string]any{
			"type": "tool_result", "tool_use_id": toolUseID, "content": output, "is_error": isError,
		}}},
	})
}

// message writes a message of the SDK, with the fields every message carries.
func (a *fakeAgent) message(msg map[string]any) {
	a.messages++
	msg["uuid"] = fmt.Sprintf("00000000-0000-4000-8000-%012d", a.messages)
	msg["session_id"] = a.session
	data, err := json.Marshal(msg)
	if err != nil {
		fakeFail(err.Error())
	}
	fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_AgentMessage{AgentMessage: &runnerv1.AgentMessage{Json: string(data)}}})
}

// fakeRecord writes start to the first free start-<n>.json of the folder of the session, and the
// environment of the runner to environ-<n>. Each file appears whole, for the test reads it as soon
// as it is there: written to a file of its own first, then linked or renamed into place.
func fakeRecord(start *runnerv1.Start) {
	data, err := protojson.Marshal(start)
	if err != nil {
		fakeFail(err.Error())
	}
	dir := start.GetCwd()
	startFile := fakeWrite(dir, data)
	environFile := fakeWrite(dir, []byte(strings.Join(os.Environ(), "\x00")))
	for n := 1; ; n++ {
		// A link, unlike a rename, fails on a name taken: the number is claimed with the file.
		err := os.Link(startFile, filepath.Join(dir, fmt.Sprintf("start-%d.json", n)))
		if errors.Is(err, os.ErrExist) {
			continue
		}
		if err != nil {
			fakeFail(err.Error())
		}
		if err := os.Remove(startFile); err != nil {
			fakeFail(err.Error())
		}
		if err := os.Rename(environFile, filepath.Join(dir, fmt.Sprintf("environ-%d", n))); err != nil {
			fakeFail(err.Error())
		}
		return
	}
}

// fakeWrite writes data to a new hidden file of dir, and returns its path.
func fakeWrite(dir string, data []byte) string {
	file, err := os.CreateTemp(dir, ".fakerunner-*")
	if err != nil {
		fakeFail(err.Error())
	}
	_, err = file.Write(data)
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		fakeFail(err.Error())
	}
	return file.Name()
}

func fakeEmit(event *runnerv1.Event) {
	data, err := proto.Marshal(event)
	if err != nil {
		fakeFail(err.Error())
	}
	if err := frame.Write(os.Stdout, data); err != nil {
		fakeFail(err.Error())
	}
}

// fakeRead hands the commands of stdin to commands, and closes it when stdin ends.
func fakeRead(commands chan<- *runnerv1.Command) {
	defer close(commands)
	for {
		payload, err := frame.Read(os.Stdin)
		if errors.Is(err, io.EOF) {
			return
		}
		if err != nil {
			fakeFail(err.Error())
		}
		cmd := &runnerv1.Command{}
		if err := proto.Unmarshal(payload, cmd); err != nil {
			fakeFail(err.Error())
		}
		commands <- cmd
	}
}

func fakeFail(why string) {
	_, _ = os.Stderr.WriteString("fakerunner: " + why + "\n")
	fakeExit(2)
}

// fakeExit ends the fake at once. os.Exit would first wait a second in a test binary built with the
// race detector, for the races of the other goroutines to be reported.
func fakeExit(code int) {
	syscall.Exit(code)
}
