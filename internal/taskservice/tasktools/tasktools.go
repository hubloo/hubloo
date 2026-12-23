// Package tasktools holds the tools the agents of the sessions of a task read it and write in it with.
// Each is given to some roles alone (docs/tasks.md), and never to an ordinary session.
package tasktools

import (
	"context"
	"encoding/json"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/taskservice"
)

// Module provides the tools of the tasks in the group of agenttools; it needs the taskservice.Agents.
var Module = fx.Module("tasktools", fx.Provide(
	agenttools.AsTool(NewReadTask),
	agenttools.AsTool(NewUpdateTask),
	agenttools.AsTool(NewWriteIntention),
	agenttools.AsTool(NewAddSubtasks),
	agenttools.AsTool(NewAddFolders),
	agenttools.AsTool(NewAddArtefact),
	agenttools.AsTool(NewProveCriterion),
	agenttools.AsTool(NewRecordPullRequest),
))

// The roles, under shorter names.
const (
	chat         = hubloov1.TaskRole_TASK_ROLE_CHAT
	panel        = hubloov1.TaskRole_TASK_ROLE_PANEL
	orchestrator = hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR
	worker       = hubloov1.TaskRole_TASK_ROLE_WORKER
	reviewer     = hubloov1.TaskRole_TASK_ROLE_REVIEWER
)

// tool is a tool of the tasks whose input is an In.
type tool[In any] struct {
	name        string
	roles       []hubloov1.TaskRole
	description string
	// properties and required are those of the schema of the input.
	properties string
	required   []string
	// guarded says that the permission mode of the session decides the calls (agenttools.Guarded).
	guarded bool
	// run does what the agent asks, and returns what it reads.
	run func(ctx context.Context, by taskservice.Agent, in In) (string, error)
}

func (t *tool[In]) Name() string { return t.name }

func (t *tool[In]) Roles() []hubloov1.TaskRole { return t.roles }

func (t *tool[In]) Description() string { return t.description }

func (t *tool[In]) FollowsPermissionMode() bool { return t.guarded }

func (t *tool[In]) InputSchema() json.RawMessage {
	required := ""
	if len(t.required) > 0 {
		required = `"required":["` + strings.Join(t.required, `","`) + `"],`
	}
	return json.RawMessage(`{"type":"object","properties":{` + t.properties + `},` + required + `"additionalProperties":false}`)
}

// Call answers a refusal as an output the agent reads, so that it asks otherwise; any other failure stays
// in the service.
func (t *tool[In]) Call(ctx context.Context, inv agenttools.Invocation) (agenttools.Result, error) {
	var in In
	if err := agenttools.DecodeInput(inv, &in); err != nil {
		return agenttools.Result{}, err //nolint:wrapcheck // says what the agent got wrong
	}
	by := taskservice.Agent{UserID: inv.UserID, SessionID: inv.SessionID, TaskID: inv.TaskID, Role: inv.TaskRole}
	out, err := t.run(ctx, by, in)
	if reason, ok := taskservice.Reason(err); ok {
		return agenttools.Result{Output: "Refused: " + reason + ".", IsError: true}, nil
	}
	if err != nil {
		return agenttools.Result{}, err
	}
	return agenttools.Result{Output: out}, nil
}

// The properties several tools share.
const (
	taskID = `"task_id":{"type":"string","description":"The task, such as tsk_01…; the one of this session when left out."}`

	// folder says which folders an agent may name.
	folder = `one a task of this tree holds, the one this session works for, or a place inside one of them. Any other is added first, by ` +
		`the user on the page of the task or by the small chat beside it, with add_folders.`

	revision = `"revision":{"type":"integer","description":"The revision read_task showed, or the one the last write of yours answered. ` +
		`The write is refused when a text of the task changed since."}`

	criteria = `"criteria":{"type":"array","description":"Criteria to add, or to say otherwise: one with an id gets the new text, ` +
		`and is to be proven again; the others stay as they are. Each is one thing a proof can show.",` +
		`"items":{"type":"object","properties":{` +
		`"id":{"type":"string","description":"The criterion to say otherwise, such as crt_01…; left out for a new one."},` +
		`"text":{"type":"string","minLength":1}},"required":["text"],"additionalProperties":false}}`
)

// criterion is a criterion of an input.
type criterion struct {
	ID   string `json:"id"`
	Text string `json:"text"`
}

func criteriaOf(given []criterion) []taskservice.Criterion {
	out := make([]taskservice.Criterion, 0, len(given))
	for _, c := range given {
		out = append(out, taskservice.Criterion(c))
	}
	return out
}
