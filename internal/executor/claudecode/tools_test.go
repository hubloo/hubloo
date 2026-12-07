package claudecode_test

import (
	"context"
	"encoding/json"
	"errors"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/executor"
	"github.com/hubloo/hubloo/internal/executor/claudecode"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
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

func invocation(id, input string) *runnerv1.Event {
	return &runnerv1.Event{Event: &runnerv1.Event_ToolInvocation{ToolInvocation: &runnerv1.ToolInvocation{
		InvocationId: id, Name: "set_title", InputJson: input,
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
