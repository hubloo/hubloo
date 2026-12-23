// Package agenttools holds the tools the agent of a session may call: the service defines them,
// whatever agent runs the session, and the modules and connectors add their own.
package agenttools

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"

	"go.uber.org/fx"

	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Group is the Fx value group the tools are provided in.
const Group = "agenttools"

// toolName is the name the agents accept for a tool.
var toolName = regexp.MustCompile(`^[a-zA-Z0-9_-]{1,64}$`)

// Module provides the Registry of the tools provided in Group.
var Module = fx.Module("agenttools", fx.Provide(NewRegistry))

var (
	// ErrUnknownTool is returned for a call of a tool the registry does not hold.
	ErrUnknownTool = errors.New("UNKNOWN_TOOL")
	// ErrDuplicateTool is returned when two tools share a name.
	ErrDuplicateTool = errors.New("DUPLICATE_TOOL")
	// ErrInvalidInputSchema is returned for a tool whose input schema is not the JSON schema of an
	// object.
	ErrInvalidInputSchema = errors.New("INVALID_INPUT_SCHEMA")
	// ErrInvalidToolName is returned for a tool whose name the agents refuse.
	ErrInvalidToolName = errors.New("INVALID_TOOL_NAME")
	// ErrInvalidInput is wrapped by a tool whose input is malformed or out of bounds; its text is
	// meant for the agent, so it can fix the call.
	ErrInvalidInput = errors.New("INVALID_INPUT")
)

// Invocation is one call of a tool by the agent of a session.
type Invocation struct {
	// UserID owns the session.
	UserID string
	// SessionID is the session whose agent calls the tool.
	SessionID string
	// TaskID is the task the session is a chat of, empty for an ordinary session.
	TaskID string
	// TaskRole is what the session does for its task, unspecified for an ordinary session.
	TaskRole hubloov1.TaskRole
	// Tool is the name the tool is called by, which the Registry gives it.
	Tool string
	// Input is the input the agent gave, in JSON.
	Input json.RawMessage
}

// Result is what a tool answers the agent.
type Result struct {
	// Output is the text the agent reads.
	Output string
	// IsError says the call failed; Output then says why.
	IsError bool
}

// Tool is a tool the agent may call.
type Tool interface {
	// Name is the identifier of the tool, such as set_title.
	Name() string
	// Description tells the agent what the tool does.
	Description() string
	// InputSchema is the JSON schema of the input, an object.
	InputSchema() json.RawMessage
	// Call runs the tool.
	Call(ctx context.Context, inv Invocation) (Result, error)
}

// Waiting is implemented by a Tool whose calls may wait for the user, such as a question the user
// answers: the runner is told that such a call lasts as long as the user takes.
type Waiting interface {
	// WaitsForUser tells whether the calls of the tool wait for the user.
	WaitsForUser() bool
}

// Guarded is implemented by a Tool whose calls the permission mode of the session may decide, as it does
// those of the tools of the agent itself: the user is asked when the mode asks. The calls of any other
// tool run without asking.
type Guarded interface {
	// FollowsPermissionMode tells whether the permission mode decides the calls of the tool.
	FollowsPermissionMode() bool
}

// TaskTool is implemented by a Tool given only to the sessions of a task, and only to those that do
// one of its roles for it.
type TaskTool interface {
	// Roles returns the roles whose sessions get the tool.
	Roles() []hubloov1.TaskRole
}

// Registry holds the tools of the service.
type Registry interface {
	// Tools returns the tools a session of role gets, sorted by name: the ordinary ones, and those
	// of its role. An ordinary session, of the unspecified role, gets no TaskTool.
	Tools(role hubloov1.TaskRole) []Tool
	// Call runs the tool named name, which it tells as the Tool of inv, or fails with
	// ErrUnknownTool, as it does for a tool the role of inv does not get.
	Call(ctx context.Context, name string, inv Invocation) (Result, error)
}

// RegistryParams are the tools Fx collects from Group.
type RegistryParams struct {
	fx.In

	Tools []Tool `group:"agenttools"`
}

// NewRegistry returns the registry of the tools provided in Group.
func NewRegistry(p RegistryParams) (Registry, error) {
	return NewRegistryOf(p.Tools...)
}

// NewRegistryOf returns the registry of tools, which must have distinct names of 1 to 64 letters,
// digits, underscores or hyphens.
func NewRegistryOf(tools ...Tool) (Registry, error) {
	byName := make(map[string]Tool, len(tools))
	for _, t := range tools {
		if !toolName.MatchString(t.Name()) {
			return nil, fmt.Errorf("%w: %q", ErrInvalidToolName, t.Name())
		}
		if _, ok := byName[t.Name()]; ok {
			return nil, fmt.Errorf("%w: %s", ErrDuplicateTool, t.Name())
		}
		byName[t.Name()] = t
	}
	sorted := slices.Clone(tools)
	slices.SortFunc(sorted, func(a, b Tool) int { return strings.Compare(a.Name(), b.Name()) })
	return &registry{byName: byName, sorted: sorted}, nil
}

// AsTool annotates the constructor of a Tool so that Fx provides it in Group.
func AsTool(constructor any) any {
	return fx.Annotate(constructor, fx.As(new(Tool)), fx.ResultTags(`group:"agenttools"`))
}

type registry struct {
	byName map[string]Tool
	sorted []Tool
}

// given tells whether a session of role gets t.
func given(t Tool, role hubloov1.TaskRole) bool {
	of, ok := t.(TaskTool)
	if !ok {
		return true
	}
	return role != hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED && slices.Contains(of.Roles(), role)
}

func (r *registry) Tools(role hubloov1.TaskRole) []Tool {
	tools := make([]Tool, 0, len(r.sorted))
	for _, t := range r.sorted {
		if given(t, role) {
			tools = append(tools, t)
		}
	}
	return tools
}

func (r *registry) Call(ctx context.Context, name string, inv Invocation) (Result, error) {
	t, ok := r.byName[name]
	if !ok || !given(t, inv.TaskRole) {
		return Result{}, fmt.Errorf("%w: %s", ErrUnknownTool, name)
	}
	inv.Tool = name
	return t.Call(ctx, inv)
}

// Definitions describes tools for a runner, marking those whose calls wait for the user (Waiting) and
// those whose calls the permission mode decides (Guarded).
// It fails on a tool whose input schema is not the JSON schema of an object, the only input the
// agents take.
func Definitions(tools []Tool) ([]*runnerv1.ToolDefinition, error) {
	definitions := make([]*runnerv1.ToolDefinition, 0, len(tools))
	for _, t := range tools {
		schema := t.InputSchema()
		if err := checkObjectSchema(schema); err != nil {
			return nil, fmt.Errorf("%w: %s: %s", ErrInvalidInputSchema, t.Name(), err.Error())
		}
		waiting, waits := t.(Waiting)
		guarded, guards := t.(Guarded)
		definitions = append(definitions, &runnerv1.ToolDefinition{
			Name:                  t.Name(),
			Description:           t.Description(),
			InputSchemaJson:       string(schema),
			WaitsForUser:          waits && waiting.WaitsForUser(),
			FollowsPermissionMode: guards && guarded.FollowsPermissionMode(),
		})
	}
	return definitions, nil
}

// checkObjectSchema checks that schema is a JSON schema whose root is a plain object: the runner
// reads the properties of the root, so it cannot take a root that composes or refers to others.
func checkObjectSchema(schema json.RawMessage) error {
	var root map[string]json.RawMessage
	if err := json.Unmarshal(schema, &root); err != nil {
		return fmt.Errorf("read the schema: %w", err)
	}
	for _, keyword := range []string{"allOf", "anyOf", "oneOf", "$ref"} {
		if _, ok := root[keyword]; ok {
			return fmt.Errorf("the root uses %s", keyword)
		}
	}
	var rootType string
	if json.Unmarshal(root["type"], &rootType) != nil || rootType != "object" {
		return errors.New("the root is not an object")
	}
	var properties map[string]json.RawMessage
	if raw, ok := root["properties"]; ok && json.Unmarshal(raw, &properties) != nil {
		return errors.New("the properties are not an object")
	}
	return nil
}

// ToolResult answers the invocation invocationID of a runner with what a call returned. The agent
// reads why an input was refused, so it can fix the call; any other failure stays in the service.
func ToolResult(invocationID string, res Result, err error) *runnerv1.ToolResult {
	switch {
	case err == nil:
		return &runnerv1.ToolResult{InvocationId: invocationID, OutputText: res.Output, IsError: res.IsError}
	case errors.Is(err, ErrInvalidInput), errors.Is(err, ErrUnknownTool):
		return &runnerv1.ToolResult{InvocationId: invocationID, OutputText: err.Error(), IsError: true}
	default:
		return &runnerv1.ToolResult{InvocationId: invocationID, OutputText: "the tool failed", IsError: true}
	}
}

// DecodeInput reads the JSON input of inv into v, refusing unknown fields; a malformed input wraps
// ErrInvalidInput.
func DecodeInput(inv Invocation, v any) error {
	dec := json.NewDecoder(bytes.NewReader(inv.Input))
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		return fmt.Errorf("%w: %s", ErrInvalidInput, err.Error())
	}
	return nil
}
