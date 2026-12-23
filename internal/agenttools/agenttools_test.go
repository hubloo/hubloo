package agenttools_test

import (
	"encoding/json"
	"errors"
	"slices"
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
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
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

	assert.Equal(t, []agenttools.Tool{alpha, zeta}, registry.Tools(ordinary))
}

// ordinary is the role of a session of no task.
const ordinary = hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED

// taskTool is a tool given only to the sessions of a task that have one of its roles.
type taskTool struct {
	agenttools.Tool
	roles []hubloov1.TaskRole
}

func (t taskTool) Roles() []hubloov1.TaskRole { return t.roles }

func TestRegistryGivesTheToolsOfATaskToItsRolesAlone(t *testing.T) {
	const (
		chat     = hubloov1.TaskRole_TASK_ROLE_CHAT
		panel    = hubloov1.TaskRole_TASK_ROLE_PANEL
		reviewer = hubloov1.TaskRole_TASK_ROLE_REVIEWER
	)
	called := agenttools.Result{Output: "done"}
	tools := []agenttools.Tool{
		named(t, "set_title"),
		taskTool{Tool: named(t, "read_task"), roles: []hubloov1.TaskRole{chat, panel}},
		taskTool{Tool: named(t, "write_brief"), roles: []hubloov1.TaskRole{chat}},
		// A role left unspecified names no session.
		taskTool{Tool: named(t, "stray"), roles: []hubloov1.TaskRole{ordinary}},
	}
	registry, err := agenttools.NewRegistryOf(tools...)
	require.NoError(t, err)

	for role, want := range map[hubloov1.TaskRole][]string{
		ordinary: {"set_title"},
		chat:     {"read_task", "set_title", "write_brief"},
		panel:    {"read_task", "set_title"},
		reviewer: {"set_title"},
	} {
		got := []string{}
		for _, tool := range registry.Tools(role) {
			got = append(got, tool.Name())
		}
		assert.Equal(t, want, got, role)

		for _, tool := range tools {
			inv := agenttools.Invocation{SessionID: "ses_1", TaskID: "tsk_1", TaskRole: role}
			if !slices.Contains(want, tool.Name()) {
				_, err := registry.Call(t.Context(), tool.Name(), inv)
				require.ErrorIs(t, err, agenttools.ErrUnknownTool, "%s to %s", tool.Name(), role)
				continue
			}
			played := tool
			if of, ok := tool.(taskTool); ok {
				played = of.Tool
			}
			reached := inv
			reached.Tool = tool.Name()
			played.(*mocks.Tool).EXPECT().Call(mock.Anything, reached).Return(called, nil).Once()
			res, err := registry.Call(t.Context(), tool.Name(), inv)
			require.NoError(t, err)
			assert.Equal(t, called, res)
		}
	}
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

	require.Len(t, registry.Tools(ordinary), 1)
	assert.Equal(t, "set_title", registry.Tools(ordinary)[0].Name())
}

func TestDefinitionsDescribeTheTools(t *testing.T) {
	tool := named(t, "set_title")
	tool.EXPECT().Description().Return("Names the session.")
	tool.EXPECT().InputSchema().Return(json.RawMessage(`{"type":"object"}`))
	registry, err := agenttools.NewRegistryOf(tool)
	require.NoError(t, err)

	definitions, err := agenttools.Definitions(registry.Tools(ordinary))

	require.NoError(t, err)
	require.Len(t, definitions, 1)
	assert.Equal(t, "set_title", definitions[0].GetName())
	assert.Equal(t, "Names the session.", definitions[0].GetDescription())
	assert.JSONEq(t, `{"type":"object"}`, definitions[0].GetInputSchemaJson())
}

// described returns a tool named name that takes any object.
func described(t *testing.T, name string) *mocks.Tool {
	t.Helper()
	tool := named(t, name)
	tool.EXPECT().Description().Return("A tool.")
	tool.EXPECT().InputSchema().Return(json.RawMessage(`{"type":"object"}`))
	return tool
}

// waitingTool is a tool that says whether its calls wait for the user.
type waitingTool struct {
	agenttools.Tool
	waits bool
}

func (w waitingTool) WaitsForUser() bool { return w.waits }

func TestDefinitionsSayWhichToolsWaitForTheUser(t *testing.T) {
	registry, err := agenttools.NewRegistryOf(
		described(t, "plain"),
		waitingTool{Tool: described(t, "asks"), waits: true},
		waitingTool{Tool: described(t, "shows"), waits: false},
	)
	require.NoError(t, err)

	definitions, err := agenttools.Definitions(registry.Tools(ordinary))

	require.NoError(t, err)
	waits := map[string]bool{}
	for _, d := range definitions {
		waits[d.GetName()] = d.GetWaitsForUser()
	}
	assert.Equal(t, map[string]bool{"asks": true, "plain": false, "shows": false}, waits)
}

// guardedTool is a tool that says whether the permission mode decides its calls.
type guardedTool struct {
	agenttools.Tool
	follows bool
}

func (g guardedTool) FollowsPermissionMode() bool { return g.follows }

func TestDefinitionsSayWhichToolsFollowThePermissionMode(t *testing.T) {
	registry, err := agenttools.NewRegistryOf(
		described(t, "plain"),
		guardedTool{Tool: described(t, "guarded"), follows: true},
		guardedTool{Tool: described(t, "free"), follows: false},
	)
	require.NoError(t, err)

	definitions, err := agenttools.Definitions(registry.Tools(ordinary))

	require.NoError(t, err)
	follows := map[string]bool{}
	for _, d := range definitions {
		follows[d.GetName()] = d.GetFollowsPermissionMode()
	}
	assert.Equal(t, map[string]bool{"guarded": true, "plain": false, "free": false}, follows)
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

		_, err = agenttools.Definitions(registry.Tools(ordinary))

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
