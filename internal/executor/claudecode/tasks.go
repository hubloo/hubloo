package claudecode

import (
	"encoding/json"
	"slices"
	"strconv"

	"github.com/hubloo/hubloo/internal/executor"
)

// taskCall is a call of a tool of the tasks, kept until its result says what changed.
type taskCall struct {
	name  string
	input json.RawMessage
}

// taskInput is the input of TodoWrite, TaskCreate and TaskUpdate.
type taskInput struct {
	Todos []struct {
		Content    string `json:"content"`
		Status     string `json:"status"`
		ActiveForm string `json:"activeForm"`
	} `json:"todos"`
	TaskID     string  `json:"taskId"`
	Subject    *string `json:"subject"`
	ActiveForm *string `json:"activeForm"`
	Status     *string `json:"status"`
}

// taskResult is the structured result of TaskCreate, TaskUpdate and TaskList.
type taskResult struct {
	Success *bool `json:"success"`
	Task    struct {
		ID      string `json:"id"`
		Subject string `json:"subject"`
	} `json:"task"`
	Tasks *[]struct {
		ID      string `json:"id"`
		Subject string `json:"subject"`
		Status  string `json:"status"`
	} `json:"tasks"`
}

// taskUsed records a call of a tool of the tasks by the agent of the session. TodoWrite gives the
// whole list at once; the others change it once their result says how.
func (t *translator) taskUsed(block contentBlock) {
	if block.Name != "TodoWrite" {
		t.taskCalls[block.ID] = taskCall{name: block.Name, input: block.Input}
		return
	}
	var in taskInput
	if json.Unmarshal(block.Input, &in) != nil {
		return
	}
	tasks := make([]executor.Task, 0, len(in.Todos))
	for i, todo := range in.Todos {
		tasks = append(tasks, executor.Task{
			ID: strconv.Itoa(i + 1), Subject: todo.Content, ActiveForm: todo.ActiveForm, Status: todo.Status,
		})
	}
	t.setTasks(tasks)
}

// taskDone applies the result of a call of a tool of the tasks.
func (t *translator) taskDone(call taskCall, failed bool, structured json.RawMessage) {
	var in taskInput
	var res taskResult
	if failed || json.Unmarshal(call.input, &in) != nil || json.Unmarshal(structured, &res) != nil {
		return
	}
	tasks := slices.Clone(t.tasks)
	switch call.name {
	case "TaskCreate":
		if res.Task.ID == "" {
			return
		}
		task := executor.Task{ID: res.Task.ID, Subject: res.Task.Subject, Status: "pending"}
		if in.Subject != nil && task.Subject == "" {
			task.Subject = *in.Subject
		}
		if in.ActiveForm != nil {
			task.ActiveForm = *in.ActiveForm
		}
		tasks = append(tasks, task)
	case "TaskUpdate":
		if res.Success != nil && !*res.Success {
			return
		}
		i := slices.IndexFunc(tasks, func(task executor.Task) bool { return task.ID == in.TaskID })
		if i < 0 {
			return
		}
		if in.Status != nil && *in.Status == "deleted" {
			tasks = slices.Delete(tasks, i, i+1)
			break
		}
		if in.Subject != nil {
			tasks[i].Subject = *in.Subject
		}
		if in.ActiveForm != nil {
			tasks[i].ActiveForm = *in.ActiveForm
		}
		if in.Status != nil {
			tasks[i].Status = *in.Status
		}
	case "TaskList":
		if res.Tasks == nil {
			return
		}
		listed := make([]executor.Task, 0, len(*res.Tasks))
		for _, task := range *res.Tasks {
			known := executor.Task{ID: task.ID, Subject: task.Subject, Status: task.Status}
			if i := slices.IndexFunc(tasks, func(k executor.Task) bool { return k.ID == task.ID }); i >= 0 {
				known.ActiveForm = tasks[i].ActiveForm
			}
			listed = append(listed, known)
		}
		tasks = listed
	}
	t.setTasks(tasks)
}

func (t *translator) setTasks(tasks []executor.Task) {
	if slices.Equal(tasks, t.tasks) {
		return
	}
	t.tasks = tasks
	t.out = append(t.out, executor.Tasks{Tasks: slices.Clone(tasks)})
}
