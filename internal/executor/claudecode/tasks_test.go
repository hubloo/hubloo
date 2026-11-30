package claudecode

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
)

func TestTheTasksOfTheAgentAreAList(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "tasks.jsonl")

	assert.Empty(t, upserts(updates))
	lists := ofType[executor.Tasks](updates)
	require.Len(t, lists, 5)
	assert.Equal(t, []executor.Task{
		{ID: "1", Subject: "Keep next in redirectTo", ActiveForm: "Keeping next in redirectTo", Status: "in_progress"},
		{ID: "2", Subject: "Test the redirect", ActiveForm: "Testing the redirect", Status: "pending"},
	}, lists[0].Tasks)
	assert.Equal(t, executor.Task{
		ID: "3", Subject: "Document the redirect", ActiveForm: "Documenting the redirect", Status: "pending",
	}, lists[1].Tasks[2])
	assert.Equal(t, "completed", lists[2].Tasks[0].Status)
	assert.Len(t, lists[3].Tasks, 2)
	assert.Equal(t, []executor.Task{
		{ID: "1", Subject: "Keep next in redirectTo", ActiveForm: "Keeping next in redirectTo", Status: "completed"},
		{ID: "3", Subject: "Document the redirect", ActiveForm: "Documenting the redirect", Status: "in_progress"},
	}, lists[4].Tasks)
}

func taskUse(id, name, input string) string {
	return `{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"` + id + `","name":"` + name +
		`","input":` + input + `}]}}`
}

func taskResultOf(id, structured string, failed bool) string {
	isError := "false"
	if failed {
		isError = "true"
	}
	return `{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"` + id +
		`","content":"ok","is_error":` + isError + `}]},"tool_use_result":` + structured + `}`
}

func TestTaskCallsThatChangeNothingSayNothing(t *testing.T) {
	tr, _ := busy(t)
	calls := []struct{ id, name, input, result string }{
		{"t1", "TodoWrite", `"not a list"`, `{}`},
		{"t2", "TaskCreate", `{"subject":"x"}`, `{"task":{}}`},
		{"t3", "TaskUpdate", `{"taskId":"9","status":"completed"}`, `{"success":true}`},
		{"t4", "TaskList", `{}`, `{}`},
		{"t5", "TaskGet", `{"taskId":"1"}`, `{"task":{"id":"1","subject":"x"}}`},
		{"t6", "TaskCreate", `{"subject":"x"}`, `"not an object"`},
		{"t8", "TaskUpdate", `{"taskId":"1","status":"completed"}`, `{"success":false,"taskId":"1","error":"Task not found"}`},
	}

	var updates []executor.Update
	for _, c := range calls {
		updates = append(updates, tr.event(agentEvent(taskUse(c.id, c.name, c.input)))...)
		updates = append(updates, tr.event(agentEvent(taskResultOf(c.id, c.result, false)))...)
	}
	updates = append(updates, tr.event(agentEvent(taskUse("t7", "TaskCreate", `{"subject":"x"}`)))...)
	updates = append(updates, tr.event(agentEvent(taskResultOf("t7", `{"task":{"id":"1","subject":"x"}}`, true)))...)

	assert.Empty(t, ofType[executor.Tasks](updates))
	assert.Empty(t, upserts(updates))
}

func TestATaskCreatedWithoutSubjectInItsResultKeepsTheOneAsked(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(taskUse("t1", "TaskCreate", `{"subject":"Asked"}`)))

	lists := ofType[executor.Tasks](tr.event(agentEvent(taskResultOf("t1", `{"task":{"id":"1"}}`, false))))

	require.Len(t, lists, 1)
	assert.Equal(t, []executor.Task{{ID: "1", Subject: "Asked", Status: "pending"}}, lists[0].Tasks)
	updated := ofType[executor.Tasks](append(
		tr.event(agentEvent(taskUse("t2", "TaskUpdate", `{"taskId":"1","subject":"Renamed","activeForm":"Renaming"}`))),
		tr.event(agentEvent(taskResultOf("t2", `{"success":true}`, false)))...))
	require.Len(t, updated, 1)
	assert.Equal(t, []executor.Task{{ID: "1", Subject: "Renamed", ActiveForm: "Renaming", Status: "pending"}}, updated[0].Tasks)
}

func TestAFailedTaskUpdateChangesNothing(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(taskUse("t1", "TaskCreate", `{"subject":"Asked"}`)))
	tr.event(agentEvent(taskResultOf("t1", `{"task":{"id":"1","subject":"Asked"}}`, false)))
	tr.event(agentEvent(taskUse("t2", "TaskUpdate", `{"taskId":"1","status":"completed"}`)))

	updates := tr.event(agentEvent(taskResultOf("t2", `{"success":false,"taskId":"1","updatedFields":[],"error":"blocked"}`, false)))

	assert.Empty(t, ofType[executor.Tasks](updates))
}
