// Package runtools holds the tools the agents of an execution work with: they say where a sub-task
// stands, write to each other, start the sub-tasks that are ready and have the pull requests reviewed.
package runtools

import (
	"context"
	"encoding/json"
	"errors"
	"slices"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/taskrun"
)

// Module provides the tools of the executions in the group of agenttools; it needs an Execution.
var Module = fx.Module("agenttools-runtools", fx.Provide(fx.Annotate(New, fx.ResultTags(`group:"agenttools,flatten"`))))

// Start is a sub-task to start, with what the orchestrator adds to the first message of its agent.
type Start struct {
	TaskID string `json:"task_id"`
	Note   string `json:"note"`
}

// Execution is what the agent of a session does in its execution. Each call answers what the agent is
// told, or a taskrun.RefusedError for what it may not have now.
type Execution interface {
	// Block blocks the sub-task the agent does, or the task for the agent that drives the execution,
	// until the user answers. reason is what the page of the task says of it.
	Block(ctx context.Context, userID, sessionID, reason string) (string, error)
	// Finish says the agent is done with its sub-task, whose criteria are all met.
	Finish(ctx context.Context, userID, sessionID string) (string, error)
	// Message sends text to another agent of the execution: that of a sub-task, of the task itself for
	// the one that drives the execution, or of a pull request for its reviewer.
	Message(ctx context.Context, userID, sessionID, to, text string) (string, error)
	// StartSubtasks has sub-tasks that are ready done, all or none.
	StartSubtasks(ctx context.Context, userID, sessionID string, subtasks []Start) (string, error)
	// MarkMerged says the work of a sub-task is where it belongs, unchanged telling that it left the
	// repository as it was: the sub-task is done.
	MarkMerged(ctx context.Context, userID, sessionID, taskID string, unchanged bool) (string, error)
	// StartReview has a pull request of the task read by a reviewer.
	StartReview(ctx context.Context, userID, sessionID, url string) (string, error)
	// FinishReview ends the review of the agent, with the changes it asks for; empty approves.
	FinishReview(ctx context.Context, userID, sessionID, changes string) (string, error)
}

// The roles, under shorter names.
const (
	orchestrator = hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR
	worker       = hubloov1.TaskRole_TASK_ROLE_WORKER
	reviewer     = hubloov1.TaskRole_TASK_ROLE_REVIEWER
)

// tool is a tool of the executions, given to the sessions of its roles.
type tool struct {
	name, description, schema string
	roles                     []hubloov1.TaskRole
	call                      func(ctx context.Context, inv agenttools.Invocation) (string, error)
}

func (t *tool) Name() string { return t.name }

func (t *tool) Description() string { return t.description }

func (t *tool) InputSchema() json.RawMessage { return json.RawMessage(t.schema) }

func (t *tool) Roles() []hubloov1.TaskRole { return slices.Clone(t.roles) }

// Call tells the agent why it was refused, so that it can do otherwise.
func (t *tool) Call(ctx context.Context, inv agenttools.Invocation) (agenttools.Result, error) {
	output, err := t.call(ctx, inv)
	var refused taskrun.RefusedError
	if errors.As(err, &refused) {
		return agenttools.Result{Output: "Refused: " + refused.Why, IsError: true}, nil
	}
	return agenttools.Result{Output: output}, err
}

const noInput = `{"type":"object","properties":{},"additionalProperties":false}`

// New returns the tools that act on e.
func New(e Execution) []agenttools.Tool {
	return []agenttools.Tool{
		&tool{
			name: "block_task", roles: []hubloov1.TaskRole{orchestrator, worker},
			description: "Blocks the sub-task you do, or the whole task when you drive its execution, until the user answers. " +
				"Then ask your question as the last message of your turn.",
			schema: `{"type":"object","properties":{"reason":{"type":"string","minLength":1,"description":"Your question, or what is ` +
				`missing, in one short sentence in the language of the user: the page of the task shows it to people."}},` +
				`"required":["reason"],"additionalProperties":false}`,
			call: func(ctx context.Context, inv agenttools.Invocation) (string, error) {
				var in struct {
					Reason string `json:"reason"`
				}
				return decoded(inv, &in, func() (string, error) { return e.Block(ctx, inv.UserID, inv.SessionID, in.Reason) })
			},
		},
		&tool{
			name: "finish_subtask", roles: []hubloov1.TaskRole{worker}, schema: noInput,
			description: "Says your sub-task is done: its criteria have their proof, and its work is committed and rebased on the " +
				"branch of the task when it has one. Refused while a criterion is not met.",
			call: func(ctx context.Context, inv agenttools.Invocation) (string, error) {
				return decoded(inv, &struct{}{}, func() (string, error) { return e.Finish(ctx, inv.UserID, inv.SessionID) })
			},
		},
		&tool{
			name: "message_agent", roles: []hubloov1.TaskRole{orchestrator, worker, reviewer},
			description: "Writes to another agent of the task, which gets the message at once. Its answer, if it has one, comes " +
				"as a message too: never wait for it in a loop.",
			schema: `{"type":"object","properties":{"to":{"type":"string","minLength":1,` +
				`"description":"Who gets it: the identifier of a sub-task for its agent, \"orchestrator\", or the address of a pull request for its reviewer."},` +
				`"text":{"type":"string","minLength":1,"description":"The message: what the other agent has to know, by exact names."}},` +
				`"required":["to","text"],"additionalProperties":false}`,
			call: func(ctx context.Context, inv agenttools.Invocation) (string, error) {
				var in struct {
					To   string `json:"to"`
					Text string `json:"text"`
				}
				return decoded(inv, &in, func() (string, error) { return e.Message(ctx, inv.UserID, inv.SessionID, in.To, in.Text) })
			},
		},
		&tool{
			name: "start_subtasks", roles: []hubloov1.TaskRole{orchestrator},
			description: "Starts sub-tasks that are ready, all in one call: each gets an agent of its own, or runs in this chat, one at " +
				"a time, when you do them yourself.",
			schema: `{"type":"object","properties":{"subtasks":{"type":"array","minItems":1,"items":{"type":"object","properties":{` +
				`"task_id":{"type":"string","description":"The identifier of the sub-task."},` +
				`"note":{"type":"string","description":"What its agent has to know that the sub-task does not say; leave it out when there is nothing."}},` +
				`"required":["task_id"],"additionalProperties":false}}},"required":["subtasks"],"additionalProperties":false}`,
			call: func(ctx context.Context, inv agenttools.Invocation) (string, error) {
				var in struct {
					Subtasks []Start `json:"subtasks"`
				}
				return decoded(inv, &in, func() (string, error) { return e.StartSubtasks(ctx, inv.UserID, inv.SessionID, in.Subtasks) })
			},
		},
		&tool{
			name: "mark_merged", roles: []hubloov1.TaskRole{orchestrator},
			description: "Says the work of a sub-task is where it belongs, merged into the branch of the task and pushed when it has " +
				"one: the sub-task is done, and what waited for it may start.",
			schema: `{"type":"object","properties":{"task_id":{"type":"string","description":"The identifier of the sub-task."},` +
				`"unchanged":{"type":"boolean","description":"Whether the sub-task changed nothing in the repository, so that there was nothing to merge."}},` +
				`"required":["task_id"],"additionalProperties":false}`,
			call: func(ctx context.Context, inv agenttools.Invocation) (string, error) {
				var in struct {
					TaskID    string `json:"task_id"`
					Unchanged bool   `json:"unchanged"`
				}
				return decoded(inv, &in, func() (string, error) {
					return e.MarkMerged(ctx, inv.UserID, inv.SessionID, in.TaskID, in.Unchanged)
				})
			},
		},
		&tool{
			name: "start_review", roles: []hubloov1.TaskRole{orchestrator},
			description: "Has a pull request recorded on the task read by a reviewer, again when it changed since. You get a message " +
				"once the review ends.",
			schema: `{"type":"object","properties":{"url":{"type":"string","minLength":1,"description":"The address of the pull request."}},` +
				`"required":["url"],"additionalProperties":false}`,
			call: func(ctx context.Context, inv agenttools.Invocation) (string, error) {
				var in struct {
					URL string `json:"url"`
				}
				return decoded(inv, &in, func() (string, error) { return e.StartReview(ctx, inv.UserID, inv.SessionID, in.URL) })
			},
		},
		&tool{
			name: "finish_review", roles: []hubloov1.TaskRole{reviewer},
			description: "Ends your review of a pull request of the task: approves it, or gives the changes it needs to the orchestrator.",
			schema: `{"type":"object","properties":{"approved":{"type":"boolean","description":"Whether the pull request is good as it is."},` +
				`"changes":{"type":"string","description":"When it is not: what must change and why, each with its file and its line."}},` +
				`"required":["approved"],"additionalProperties":false}`,
			call: func(ctx context.Context, inv agenttools.Invocation) (string, error) {
				var in struct {
					Approved bool   `json:"approved"`
					Changes  string `json:"changes"`
				}
				return decoded(inv, &in, func() (string, error) {
					if in.Approved != (in.Changes == "") {
						return "", taskrun.RefusedError{Why: "Either approve the pull request, or say what must change."}
					}
					return e.FinishReview(ctx, inv.UserID, inv.SessionID, in.Changes)
				})
			},
		},
	}
}

// decoded reads the input of a call into v, then runs it.
func decoded(inv agenttools.Invocation, v any, run func() (string, error)) (string, error) {
	if err := agenttools.DecodeInput(inv, v); err != nil {
		return "", err
	}
	return run()
}
