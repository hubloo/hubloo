package runtools_test

import (
	"encoding/json"
	"errors"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/agenttools"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskrun/runtools"
	"github.com/hubloo/hubloo/internal/taskrun/runtools/mocks"
)

const (
	orchestrator = hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR
	worker       = hubloov1.TaskRole_TASK_ROLE_WORKER
	reviewer     = hubloov1.TaskRole_TASK_ROLE_REVIEWER
)

// registry returns the tools of the module on e, as the service provides them.
func registry(t *testing.T, e runtools.Execution) agenttools.Registry {
	t.Helper()
	var tools agenttools.Registry
	fxtest.New(t, agenttools.Module, runtools.Module,
		fx.Provide(func() runtools.Execution { return e }), fx.Populate(&tools),
	).RequireStart().RequireStop()
	return tools
}

func TestEachRoleHasTheToolsOfTheDesign(t *testing.T) {
	tools := registry(t, mocks.NewExecution(t))
	for role, want := range map[hubloov1.TaskRole][]string{
		hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED: {},
		hubloov1.TaskRole_TASK_ROLE_CHAT:        {},
		hubloov1.TaskRole_TASK_ROLE_PANEL:       {},
		orchestrator:                            {"block_task", "mark_merged", "message_agent", "start_review", "start_subtasks"},
		worker:                                  {"block_task", "finish_subtask", "message_agent"},
		reviewer:                                {"finish_review", "message_agent"},
	} {
		definitions, err := agenttools.Definitions(tools.Tools(role))
		require.NoError(t, err)
		names := []string{}
		for _, d := range definitions {
			names = append(names, d.GetName())
			assert.Contains(t, d.GetDescription(), "task", "%s is found by a search for the tools of the tasks", d.GetName())
		}
		assert.Equal(t, want, names, role)
	}
}

func TestAToolReachesTheExecutionOfItsSession(t *testing.T) {
	for name, c := range map[string]struct {
		tool, input string
		role        hubloov1.TaskRole
		expect      func(e *mocks.Execution_Expecter) *mock.Call
	}{
		"block": {"block_task", `{"reason":"Which route?"}`, worker, func(e *mocks.Execution_Expecter) *mock.Call {
			return e.Block(mock.Anything, "usr_1", "ses_1", "Which route?").Call
		}},
		"finish": {"finish_subtask", `{}`, worker, func(e *mocks.Execution_Expecter) *mock.Call {
			return e.Finish(mock.Anything, "usr_1", "ses_1").Call
		}},
		"message": {"message_agent", `{"to":"tsk_1","text":"The route is /v1/share"}`, reviewer, func(e *mocks.Execution_Expecter) *mock.Call {
			return e.Message(mock.Anything, "usr_1", "ses_1", "tsk_1", "The route is /v1/share").Call
		}},
		"start": {
			"start_subtasks", `{"subtasks":[{"task_id":"tsk_1","note":"First"},{"task_id":"tsk_2"}]}`, orchestrator,
			func(e *mocks.Execution_Expecter) *mock.Call {
				return e.StartSubtasks(mock.Anything, "usr_1", "ses_1", []runtools.Start{{TaskID: "tsk_1", Note: "First"}, {TaskID: "tsk_2"}}).Call
			},
		},
		"merged": {"mark_merged", `{"task_id":"tsk_1","unchanged":true}`, orchestrator, func(e *mocks.Execution_Expecter) *mock.Call {
			return e.MarkMerged(mock.Anything, "usr_1", "ses_1", "tsk_1", true).Call
		}},
		"review": {"start_review", `{"url":"https://github.com/acme/api/pull/1"}`, orchestrator, func(e *mocks.Execution_Expecter) *mock.Call {
			return e.StartReview(mock.Anything, "usr_1", "ses_1", "https://github.com/acme/api/pull/1").Call
		}},
		"approve": {"finish_review", `{"approved":true}`, reviewer, func(e *mocks.Execution_Expecter) *mock.Call {
			return e.FinishReview(mock.Anything, "usr_1", "ses_1", "").Call
		}},
		"ask for changes": {"finish_review", `{"approved":false,"changes":"main.go:3 leaks"}`, reviewer, func(e *mocks.Execution_Expecter) *mock.Call {
			return e.FinishReview(mock.Anything, "usr_1", "ses_1", "main.go:3 leaks").Call
		}},
	} {
		t.Run(name, func(t *testing.T) {
			inv := agenttools.Invocation{UserID: "usr_1", SessionID: "ses_1", TaskRole: c.role, Input: json.RawMessage(c.input)}
			e := mocks.NewExecution(t)
			c.expect(e.EXPECT()).Return("Done.", nil)
			got, err := registry(t, e).Call(t.Context(), c.tool, inv)
			require.NoError(t, err)
			assert.Equal(t, agenttools.Result{Output: "Done."}, got)

			e = mocks.NewExecution(t)
			c.expect(e.EXPECT()).Return("", taskrun.RefusedError{Why: "Not now."})
			got, err = registry(t, e).Call(t.Context(), c.tool, inv)
			require.NoError(t, err)
			assert.Equal(t, agenttools.Result{Output: "Refused: Not now.", IsError: true}, got, "the agent reads why")

			e = mocks.NewExecution(t)
			failure := errors.New("disk")
			c.expect(e.EXPECT()).Return("", failure)
			_, err = registry(t, e).Call(t.Context(), c.tool, inv)
			require.ErrorIs(t, err, failure)

			inv.Input = json.RawMessage(`{"other":1}`)
			_, err = registry(t, mocks.NewExecution(t)).Call(t.Context(), c.tool, inv)
			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
		})
	}
}

func TestAReviewApprovesOrSaysWhatMustChange(t *testing.T) {
	for _, input := range []string{`{"approved":false}`, `{"approved":true,"changes":"main.go:3 leaks"}`} {
		got, err := registry(t, mocks.NewExecution(t)).Call(t.Context(), "finish_review", agenttools.Invocation{
			TaskRole: reviewer, Input: json.RawMessage(input),
		})
		require.NoError(t, err)
		assert.True(t, got.IsError, input)
	}
	assert.Equal(t, "EXECUTION_REFUSED: Not now.", taskrun.RefusedError{Why: "Not now."}.Error())
}
