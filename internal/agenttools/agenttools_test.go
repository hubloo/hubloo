package agenttools_test

import (
	"encoding/json"
	"errors"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/agenttools/mocks"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
)

func named(t *testing.T, name string) *mocks.Tool {
	t.Helper()
	tool := mocks.NewTool(t)
	tool.EXPECT().Name().Return(name).Maybe()
	return tool
}

func TestRegistryListsTheToolsByName(t *testing.T) {
	zeta, alpha := named(t, "zeta"), named(t, "alpha")

	registry, err := agenttools.NewRegistryOf(zeta, alpha)
	require.NoError(t, err)

	assert.Equal(t, []agenttools.Tool{alpha, zeta}, registry.Tools())
}

func TestRegistryRefusesTwoToolsOfTheSameName(t *testing.T) {
	_, err := agenttools.NewRegistryOf(named(t, "set_title"), named(t, "set_title"))

	require.ErrorIs(t, err, agenttools.ErrDuplicateTool)
}

func TestRegistryRefusesAnInvalidName(t *testing.T) {
	for _, name := range []string{"", "set title", "set.title", strings.Repeat("a", 65)} {
		_, err := agenttools.NewRegistryOf(named(t, name))

		require.ErrorIs(t, err, agenttools.ErrInvalidToolName, name)
	}
	_, err := agenttools.NewRegistryOf(named(t, "Set-title_2"), named(t, strings.Repeat("a", 64)))
	require.NoError(t, err)
}

func TestRegistryCallsTheNamedTool(t *testing.T) {
	tool := named(t, "set_title")
	inv := agenttools.Invocation{UserID: "usr_1", SessionID: "ses_1", Input: json.RawMessage(`{}`)}
	called := inv
	called.Tool = "set_title"
	tool.EXPECT().Call(mock.Anything, called).Return(agenttools.Result{Output: "done"}, nil)
	registry, err := agenttools.NewRegistryOf(tool)
	require.NoError(t, err)

	res, err := registry.Call(t.Context(), "set_title", inv)

	require.NoError(t, err)
	assert.Equal(t, agenttools.Result{Output: "done"}, res)
}

func TestRegistryRefusesAnUnknownTool(t *testing.T) {
	registry, err := agenttools.NewRegistryOf()
	require.NoError(t, err)

	_, err = registry.Call(t.Context(), "nope", agenttools.Invocation{})

	require.ErrorIs(t, err, agenttools.ErrUnknownTool)
}

func TestModuleCollectsTheToolsOfTheGroup(t *testing.T) {
	var registry agenttools.Registry
	app := fxtest.New(t,
		agenttools.Module,
		fx.Provide(agenttools.AsTool(func() *mocks.Tool { return named(t, "set_title") })),
		fx.Populate(&registry),
	)
	app.RequireStart().RequireStop()

	require.Len(t, registry.Tools(), 1)
	assert.Equal(t, "set_title", registry.Tools()[0].Name())
}

func TestDefinitionsDescribeTheTools(t *testing.T) {
	tool := named(t, "set_title")
	tool.EXPECT().Description().Return("Names the session.")
	tool.EXPECT().InputSchema().Return(json.RawMessage(`{"type":"object"}`))
	registry, err := agenttools.NewRegistryOf(tool)
	require.NoError(t, err)

	definitions, err := agenttools.Definitions(registry)

	require.NoError(t, err)
	require.Len(t, definitions, 1)
	assert.Equal(t, "set_title", definitions[0].GetName())
	assert.Equal(t, "Names the session.", definitions[0].GetDescription())
	assert.JSONEq(t, `{"type":"object"}`, definitions[0].GetInputSchemaJson())
}

// waitingTool is a tool that says whether its calls wait for the user.
type waitingTool struct {
	agenttools.Tool
	waits bool
}

func (w waitingTool) WaitsForUser() bool { return w.waits }

func TestDefinitionsSayWhichToolsWaitForTheUser(t *testing.T) {
	described := func(name string) *mocks.Tool {
		tool := named(t, name)
		tool.EXPECT().Description().Return("A tool.")
		tool.EXPECT().InputSchema().Return(json.RawMessage(`{"type":"object"}`))
		return tool
	}
	registry, err := agenttools.NewRegistryOf(
		described("plain"),
		waitingTool{Tool: described("asks"), waits: true},
		waitingTool{Tool: described("shows"), waits: false},
	)
	require.NoError(t, err)

	definitions, err := agenttools.Definitions(registry)

	require.NoError(t, err)
	waits := map[string]bool{}
	for _, d := range definitions {
		waits[d.GetName()] = d.GetWaitsForUser()
	}
	assert.Equal(t, map[string]bool{"asks": true, "plain": false, "shows": false}, waits)
}

func TestDefinitionsRefuseASchemaThatIsNotAnObject(t *testing.T) {
	schemas := []string{
		`not json`,
		`[]`,
		`{"type":"string"}`,
		`{"properties":{}}`,
		`{"type":"object","properties":[]}`,
		`{"type":["object"]}`,
		`{"type":"object","allOf":[{"type":"object"}]}`,
		`{"type":"object","anyOf":[]}`,
		`{"type":"object","oneOf":[]}`,
		`{"$ref":"#/$defs/input"}`,
	}
	for _, schema := range schemas {
		tool := named(t, "set_title")
		tool.EXPECT().InputSchema().Return(json.RawMessage(schema))
		registry, err := agenttools.NewRegistryOf(tool)
		require.NoError(t, err)

		_, err = agenttools.Definitions(registry)

		require.ErrorIs(t, err, agenttools.ErrInvalidInputSchema, schema)
	}
}

func TestToolResultAnswersTheRunner(t *testing.T) {
	cases := map[string]struct {
		res  agenttools.Result
		err  error
		want *runnerv1.ToolResult
	}{
		"success": {
			res:  agenttools.Result{Output: "done"},
			want: &runnerv1.ToolResult{InvocationId: "inv_1", OutputText: "done"},
		},
		"error result": {
			res:  agenttools.Result{Output: "nothing to do", IsError: true},
			want: &runnerv1.ToolResult{InvocationId: "inv_1", OutputText: "nothing to do", IsError: true},
		},
		"invalid input": {
			err:  agenttools.ErrInvalidInput,
			want: &runnerv1.ToolResult{InvocationId: "inv_1", OutputText: "INVALID_INPUT", IsError: true},
		},
		"unknown tool": {
			err:  agenttools.ErrUnknownTool,
			want: &runnerv1.ToolResult{InvocationId: "inv_1", OutputText: "UNKNOWN_TOOL", IsError: true},
		},
		"failure": {
			err:  errors.New("database is locked"),
			want: &runnerv1.ToolResult{InvocationId: "inv_1", OutputText: "the tool failed", IsError: true},
		},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			assert.Equal(t, c.want, agenttools.ToolResult("inv_1", c.res, c.err))
		})
	}
}

func TestDecodeInputRefusesAMalformedInput(t *testing.T) {
	var v struct {
		Title string `json:"title"`
	}

	require.NoError(t, agenttools.DecodeInput(agenttools.Invocation{Input: json.RawMessage(`{"title":"a"}`)}, &v))
	assert.Equal(t, "a", v.Title)
	for _, input := range []string{`{"title":1}`, `{"other":"a"}`, `not json`} {
		err := agenttools.DecodeInput(agenttools.Invocation{Input: json.RawMessage(input)}, &v)
		require.ErrorIs(t, err, agenttools.ErrInvalidInput, input)
	}
}
