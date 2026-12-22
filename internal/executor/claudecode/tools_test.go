package claudecode_test

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/executor"
	"github.com/hubloo/hubloo/internal/executor/claudecode"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/tasktext"
)

// tool is a tool of hubloo the test plays: it answers its name, or fails on "fail".
type tool struct {
	name  string
	calls chan agenttools.Invocation
}

func (t *tool) Name() string                 { return t.name }
func (t *tool) Description() string          { return "Names the session." }
func (t *tool) InputSchema() json.RawMessage { return json.RawMessage(`{"type":"object"}`) }

func (t *tool) Call(_ context.Context, inv agenttools.Invocation) (agenttools.Result, error) {
	t.calls <- inv
	if string(inv.Input) == `{"fail":true}` {
		return agenttools.Result{}, errors.New("database down")
	}
	return agenttools.Result{Output: "done by " + t.name}, nil
}

var setTitle = &tool{name: "set_title", calls: make(chan agenttools.Invocation, 16)}

func newTools(t *testing.T) agenttools.Registry {
	t.Helper()
	registry, err := agenttools.NewRegistryOf(setTitle)
	require.NoError(t, err)
	return registry
}

func TestStartOffersTheToolsOfHubloo(t *testing.T) {
	l := &launcher{process: newProcess()}

	run, err := claudecode.NewExecutor(l, newTools(t), found, config.Config{}, nil).Start(t.Context(), executor.Spec{})

	require.NoError(t, err)
	require.Len(t, l.start.GetTools(), 1)
	assert.Equal(t, "set_title", l.start.GetTools()[0].GetName())
	assert.JSONEq(t, `{"type":"object"}`, l.start.GetTools()[0].GetInputSchemaJson())
	require.NoError(t, run.Stop(t.Context()))
}

// taskTool is a tool of the chats of a task, given to one role alone.
type taskTool struct {
	*tool
	role hubloov1.TaskRole
}

func (t taskTool) Roles() []hubloov1.TaskRole { return []hubloov1.TaskRole{t.role} }

// taskTools is a registry of the ordinary tool and of a tool of the chats of a task, which it also
// returns.
func taskTools(t *testing.T) (agenttools.Registry, *tool) {
	t.Helper()
	writes := &tool{name: "write_intention", calls: make(chan agenttools.Invocation, 1)}
	registry, err := agenttools.NewRegistryOf(setTitle, taskTool{tool: writes, role: hubloov1.TaskRole_TASK_ROLE_CHAT})
	require.NoError(t, err)
	return registry, writes
}

func TestAnOrdinarySessionStartsWithNothingOfTheTasks(t *testing.T) {
	registry, _ := taskTools(t)
	starts := map[string]*runnerv1.Start{}
	for name, tools := range map[string]agenttools.Registry{"without": newTools(t), "with": registry} {
		l := &launcher{process: newProcess()}
		spec := executor.Spec{UserID: "usr_1", SessionID: "ses_1", Cwd: "/tmp", SystemPromptAppend: "Answer in French."}

		run, err := claudecode.NewExecutor(l, tools, found, config.Config{}, nil).Start(t.Context(), spec)

		require.NoError(t, err)
		require.NoError(t, run.Stop(t.Context()))
		starts[name] = l.start
	}

	assert.Equal(t, claudecode.SystemPrompt()+"\nAnswer in French.\n", starts["with"].GetSystemPromptAppend())
	assert.True(t, proto.Equal(starts["without"], starts["with"]), "the tools of the tasks change what it starts with")
}

func TestAChatOfATaskStartsWithTheTextAndTheToolsOfItsRole(t *testing.T) {
	registry, _ := taskTools(t)
	for role, tools := range map[hubloov1.TaskRole][]string{
		hubloov1.TaskRole_TASK_ROLE_CHAT:  {"set_title", "write_intention"},
		hubloov1.TaskRole_TASK_ROLE_PANEL: {"set_title"},
	} {
		l := &launcher{process: newProcess()}

		run, err := claudecode.NewExecutor(l, registry, found, config.Config{}, nil).Start(t.Context(), executor.Spec{
			SessionID: "ses_1", TaskID: "tsk_1", TaskRole: role, SystemPromptAppend: "Answer in French.",
		})

		require.NoError(t, err)
		require.NoError(t, run.Stop(t.Context()))
		var offered []string
		for _, definition := range l.start.GetTools() {
			offered = append(offered, definition.GetName())
		}
		assert.Equal(t, tools, offered, role)
		text := strings.TrimSpace(tasktext.Text(role))
		assert.Equal(t, claudecode.SystemPrompt()+"\n"+text+"\n\nAnswer in French.\n", l.start.GetSystemPromptAppend(), role)
	}
}

func TestAToolOfATaskKnowsTheTaskAndTheRoleOfItsSession(t *testing.T) {
	registry, writes := taskTools(t)
	h := startRunWith(t, executor.Spec{
		UserID: "usr_1", SessionID: "ses_1", TaskID: "tsk_1", TaskRole: hubloov1.TaskRole_TASK_ROLE_CHAT,
	}, registry)

	h.process.events <- invocationOf("inv_1", "write_intention", `{}`)

	inv := <-writes.calls
	assert.Equal(t, "tsk_1", inv.TaskID)
	assert.Equal(t, hubloov1.TaskRole_TASK_ROLE_CHAT, inv.TaskRole)
	assert.False(t, h.toolResult(t, "inv_1").GetIsError())
}

func TestAnOrdinarySessionCannotCallAToolOfATask(t *testing.T) {
	registry, writes := taskTools(t)
	h := startRunWith(t, executor.Spec{UserID: "usr_1", SessionID: "ses_1"}, registry)

	h.process.events <- invocationOf("inv_2", "write_intention", `{}`)

	assert.True(t, h.toolResult(t, "inv_2").GetIsError())
	assert.Empty(t, writes.calls)
}

func invocation(id, input string) *runnerv1.Event {
	return invocationOf(id, "set_title", input)
}

func invocationOf(id, name, input string) *runnerv1.Event {
	return &runnerv1.Event{Event: &runnerv1.Event_ToolInvocation{ToolInvocation: &runnerv1.ToolInvocation{
		InvocationId: id, Name: name, InputJson: input,
	}}}
}

// toolResult waits for the ToolResult the run sends the runner.
func (h *harness) toolResult(t *testing.T, id string) *runnerv1.ToolResult {
	t.Helper()
	var result *runnerv1.ToolResult
	require.Eventually(t, func() bool {
		for _, c := range h.process.sent() {
			if r := c.GetToolResult(); r.GetInvocationId() == id {
				result = r
				return true
			}
		}
		return false
	}, testTimeout, time.Millisecond)
	return result
}

func TestAToolInvocationIsAnswered(t *testing.T) {
	h := startRunAs(t, executor.Spec{UserID: "usr_1", SessionID: "ses_1"})

	h.process.events <- invocation("inv_1", `{"title":"Fix the login"}`)

	inv := <-setTitle.calls
	assert.Equal(t, "usr_1", inv.UserID)
	assert.Equal(t, "ses_1", inv.SessionID)
	assert.JSONEq(t, `{"title":"Fix the login"}`, string(inv.Input))
	result := h.toolResult(t, "inv_1")
	assert.Equal(t, "done by set_title", result.GetOutputText())
	assert.False(t, result.GetIsError())
}

func TestAToolWithoutInputGetsAnEmptyObject(t *testing.T) {
	h := startRun(t)

	h.process.events <- invocation("inv_1", "")

	assert.JSONEq(t, `{}`, string((<-setTitle.calls).Input))
	h.toolResult(t, "inv_1")
}

func TestAFailedToolKeepsItsErrorFromTheAgent(t *testing.T) {
	h := startRun(t)

	h.process.events <- invocation("inv_1", `{"fail":true}`)

	<-setTitle.calls
	result := h.toolResult(t, "inv_1")
	assert.True(t, result.GetIsError())
	assert.Equal(t, "the tool failed", result.GetOutputText())
}

func TestTheCallsOfTheToolsOfHublooAreHidden(t *testing.T) {
	h := startRun(t)

	h.process.events <- agentMessage(`{"type":"assistant","message":{"id":"m","content":[` +
		`{"type":"tool_use","id":"toolu_T","name":"mcp__hubloo__set_title","input":{"title":"x"}},` +
		`{"type":"tool_use","id":"toolu_O","name":"mcp__hubloo__other","input":{}}]}}`)

	var names []string
	for _, u := range h.settle(t, "hidden") {
		if up, ok := u.(executor.ItemUpserted); ok {
			names = append(names, up.Item.GetToolCall().GetName())
		}
	}
	assert.Equal(t, []string{"mcp__hubloo__other"}, names)
}

// badTool offers an input that is not an object, which no runner takes.
type badTool struct{ tool }

func (badTool) InputSchema() json.RawMessage { return json.RawMessage(`{"type":"string"}`) }

func TestStartRefusesAToolTheRunnerCannotOffer(t *testing.T) {
	registry, err := agenttools.NewRegistryOf(&badTool{tool{name: "bad"}})
	require.NoError(t, err)
	l := &launcher{process: newProcess()}

	_, err = claudecode.NewExecutor(l, registry, found, config.Config{}, nil).Start(t.Context(), executor.Spec{})

	require.ErrorIs(t, err, agenttools.ErrInvalidInputSchema)
	assert.Nil(t, l.start, "no runner is launched")
}

// blocking is a tool whose calls wait until their context ends, as a question nobody answers; ended
// receives the input of each call once its context ended.
type blocking struct {
	tool
	ended chan string
}

func (b *blocking) Call(ctx context.Context, inv agenttools.Invocation) (agenttools.Result, error) {
	b.calls <- inv
	<-ctx.Done()
	b.ended <- string(inv.Input)
	return agenttools.Result{}, ctx.Err()
}

func TestAToolCancelledByTheRunnerEndsItsCall(t *testing.T) {
	ask := &blocking{tool: tool{name: "ask", calls: make(chan agenttools.Invocation, 2)}, ended: make(chan string, 2)}
	registry, err := agenttools.NewRegistryOf(ask)
	require.NoError(t, err)
	h := startRunWith(t, executor.Spec{SessionID: "ses_1"}, registry)
	for _, id := range []string{"inv_1", "inv_2"} {
		h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_ToolInvocation{ToolInvocation: &runnerv1.ToolInvocation{
			InvocationId: id, Name: "ask", InputJson: `{"id":"` + id + `"}`,
		}}}
		<-ask.calls
	}

	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_ToolCancelled{
		ToolCancelled: &runnerv1.ToolCancelled{InvocationId: "inv_1"},
	}}

	select {
	case input := <-ask.ended:
		assert.JSONEq(t, `{"id":"inv_1"}`, input)
	case <-time.After(testTimeout):
		require.FailNow(t, "the call cancelled still runs")
	}
	assert.Never(t, func() bool { return len(ask.ended) > 0 }, 50*time.Millisecond, time.Millisecond,
		"the other call goes on")
	require.NoError(t, h.run.Stop(t.Context()))
	assert.JSONEq(t, `{"id":"inv_2"}`, <-ask.ended, "the end of the run ends the other call")
}
