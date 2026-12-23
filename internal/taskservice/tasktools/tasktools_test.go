package tasktools_test

import (
	"encoding/json"
	"errors"
	"fmt"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/agenttools"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskservice"
	"github.com/hubloo/hubloo/internal/taskservice/mocks"
	"github.com/hubloo/hubloo/internal/taskservice/tasktools"
)

const (
	chat  = hubloov1.TaskRole_TASK_ROLE_CHAT
	panel = hubloov1.TaskRole_TASK_ROLE_PANEL
)

var (
	by    = taskservice.Agent{UserID: "usr_1", SessionID: "ses_1", TaskID: "tsk_1", Role: chat}
	small = taskservice.Agent{UserID: "usr_1", SessionID: "ses_1", TaskID: "tsk_1", Role: panel}
)

// registry returns the tools of the module on agents, as the service provides them.
func registry(t *testing.T, agents taskservice.Agents) agenttools.Registry {
	t.Helper()
	var tools agenttools.Registry
	fxtest.New(t, agenttools.Module, tasktools.Module,
		fx.Provide(func() taskservice.Agents { return agents }), fx.Populate(&tools),
	).RequireStart().RequireStop()
	return tools
}

func call(t *testing.T, agents taskservice.Agents, name, input string) (agenttools.Result, error) {
	t.Helper()
	return callAs(t, agents, chat, name, input)
}

func callAs(
	t *testing.T, agents taskservice.Agents, role hubloov1.TaskRole, name, input string,
) (agenttools.Result, error) {
	t.Helper()
	return registry(t, agents).Call(t.Context(), name, agenttools.Invocation{
		UserID: by.UserID, SessionID: by.SessionID, TaskID: by.TaskID, TaskRole: role, Input: json.RawMessage(input),
	})
}

func TestEachRoleHasTheToolsOfTheDesign(t *testing.T) {
	tools := registry(t, mocks.NewAgents(t))
	for role, want := range map[hubloov1.TaskRole][]string{
		hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED: {},
		chat: {
			"add_artefact", "add_subtasks", "prove_criterion", "read_task", "record_pull_request", "update_task", "write_brief",
		},
		panel:                                    {"add_artefact", "add_folders", "add_subtasks", "read_task", "update_task"},
		hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR: {"add_artefact", "prove_criterion", "read_task", "record_pull_request", "update_task"},
		hubloov1.TaskRole_TASK_ROLE_WORKER:       {"add_artefact", "prove_criterion", "read_task", "update_task", "write_brief"},
		hubloov1.TaskRole_TASK_ROLE_REVIEWER:     {"add_artefact", "read_task"},
	} {
		definitions, err := agenttools.Definitions(tools.Tools(role))
		require.NoError(t, err)
		names := []string{}
		for _, d := range definitions {
			names = append(names, d.GetName())
			assert.NotEmpty(t, d.GetDescription())
			assert.False(t, d.GetWaitsForUser())
			assert.Equal(t, d.GetName() == "add_folders", d.GetFollowsPermissionMode(), d.GetName())
		}
		assert.Equal(t, want, names, role)
	}
}

// TestTheInputsAreThoseOfTheirSchemas keeps a property the schema offers from being one the tool refuses.
func TestTheInputsAreThoseOfTheirSchemas(t *testing.T) {
	agents := mocks.NewAgents(t)
	agents.EXPECT().Read(mock.Anything, mock.Anything, mock.Anything).Return(nil, taskservice.ErrRefused).Maybe()
	agents.EXPECT().Update(mock.Anything, mock.Anything, mock.Anything).Return(0, taskservice.ErrRefused).Maybe()
	agents.EXPECT().WriteIntention(mock.Anything, mock.Anything, mock.Anything).Return(0, taskservice.ErrRefused).Maybe()
	agents.EXPECT().AddSubtasks(mock.Anything, mock.Anything, mock.Anything, mock.Anything).Return(nil, taskservice.ErrRefused).Maybe()
	agents.EXPECT().AddArtefact(mock.Anything, mock.Anything, mock.Anything).Return(nil, taskservice.ErrRefused).Maybe()
	agents.EXPECT().ProveCriterion(mock.Anything, mock.Anything, mock.Anything, mock.Anything).Return(nil, taskservice.ErrRefused).Maybe()
	agents.EXPECT().RecordPullRequest(mock.Anything, mock.Anything, mock.Anything, mock.Anything, mock.Anything).
		Return(nil, taskservice.ErrRefused).Maybe()
	agents.EXPECT().AddFolders(mock.Anything, mock.Anything, mock.Anything, mock.Anything).Return(nil, taskservice.ErrRefused).Maybe()
	for _, role := range []hubloov1.TaskRole{chat, panel} {
		for _, tool := range registry(t, agents).Tools(role) {
			var schema map[string]any
			require.NoError(t, json.Unmarshal(tool.InputSchema(), &schema), tool.Name())
			full, err := json.Marshal(sample(t, schema))
			require.NoError(t, err)

			res, err := callAs(t, agents, role, tool.Name(), string(full))

			require.NoError(t, err, "%s refuses %s", tool.Name(), full)
			assert.True(t, res.IsError)
			_, err = callAs(t, agents, role, tool.Name(), `{"unknown":1}`)
			require.ErrorIs(t, err, agenttools.ErrInvalidInput, tool.Name())
		}
	}
}

// sample returns a value a schema accepts, with every property it has.
func sample(t *testing.T, schema map[string]any) any {
	t.Helper()
	if values, ok := schema["enum"].([]any); ok {
		return values[0]
	}
	switch schema["type"] {
	case "string":
		return "text"
	case "integer":
		return 1
	case "array":
		return []any{sample(t, schema["items"].(map[string]any))}
	case "object":
		out := map[string]any{}
		properties := schema["properties"].(map[string]any)
		for name, property := range properties {
			out[name] = sample(t, property.(map[string]any))
		}
		required, _ := schema["required"].([]any)
		for _, name := range required {
			assert.Contains(t, properties, name)
		}
		assert.Equal(t, false, schema["additionalProperties"])
		return out
	}
	require.Fail(t, "an unknown type", "%v", schema["type"])
	return nil
}

func TestReadTaskWritesEverythingInOneText(t *testing.T) {
	top := &hubloov1.Task{
		Id: "tsk_1", Title: "Share a ride", Wants: []string{"Live"},
		Criteria: []*hubloov1.TaskCriterion{{Id: "crt_1", Text: "Both apps show it"}},
	}
	it := &hubloov1.Task{
		Id: "tsk_2", ParentId: "tsk_1", Title: "Dev", Description: "The code.", Status: hubloov1.TaskStatus_TASK_STATUS_RUNNING,
		Folders: []*hubloov1.TaskFolder{{Name: "api", Path: "/work/api"}, {Name: "mac", Path: "/work/mac"}}, WaitsForIds: []string{"tsk_3"},
		Wants: []string{"One route", "One table"}, NotWants: []string{"A cache"},
		Criteria: []*hubloov1.TaskCriterion{
			{Id: "crt_2", Text: "It answers", Done: true, ProofArtefactId: "art_1"},
			{Id: "crt_3", Text: "It reads well", Done: true},
			{Id: "crt_4", Text: "It refuses\nthe others"},
		},
		PullRequests: []*hubloov1.TaskPullRequest{
			{Repository: "hubloo/api", Number: 42, Title: "Share", Url: "https://github.com/hubloo/api/pull/42"},
		},
	}
	design := &hubloov1.Task{Id: "tsk_3", ParentId: "tsk_1", Title: "Design", Status: hubloov1.TaskStatus_TASK_STATUS_DONE}
	routes := &hubloov1.Task{
		Id: "tsk_4", ParentId: "tsk_2", Title: "Routes", Status: hubloov1.TaskStatus_TASK_STATUS_TODO, WaitsForIds: []string{"tsk_5"},
		Folders: []*hubloov1.TaskFolder{{Name: "api", Path: "/work/api"}}, Description: "What the app asks.\nTwo routes.",
		Criteria: []*hubloov1.TaskCriterion{{Id: "crt_5", Done: true}, {Id: "crt_6"}},
	}
	rows := &hubloov1.Task{Id: "tsk_5", ParentId: "tsk_2", Title: "Rows", Status: hubloov1.TaskStatus_TASK_STATUS_BLOCKED, BlockedReason: "No key yet"}
	index := &hubloov1.Task{Id: "tsk_6", ParentId: "tsk_5", Title: "Index", Status: 42}
	agents := mocks.NewAgents(t)
	agents.EXPECT().Read(mock.Anything, by, "tsk_2").Return(&taskservice.Reading{
		Task: it, Revision: 7, Document: "# Dev\n\nHow.", Space: "Home",
		Above: []taskservice.Above{{Task: top, Document: "# Why"}},
		Tree:  task.NewTree([]*hubloov1.Task{top, it, design, routes, rows, index}),
		Artefacts: []*hubloov1.Artefact{
			{Id: "art_1", Name: "run.txt", Version: 2, Path: "/data/1.txt"}, {Id: "art_2", Name: "Mockups", Version: 1, Url: "https://figma.com/1"},
		},
		Comments: []*hubloov1.TaskComment{{
			Text: "Ready\nto go", CreateTime: timestamppb.New(time.Date(2026, 12, 22, 9, 30, 0, 0, time.UTC)),
		}},
	}, nil)

	res, err := call(t, agents, "read_task", `{"task_id":"tsk_2"}`)

	require.NoError(t, err)
	assert.False(t, res.IsError)
	assert.Equal(t, `# Dev

- Task: tsk_2, revision 7
- Status: running
- Path: Home > Share a ride (tsk_1) > Dev
- Folders: api (/work/api), mac (/work/mac)
- Waits for: "Design" (tsk_3, done)

## Description

The code.

## Briefs of the tasks above

### Share a ride (tsk_1)
Wanted:
- Live

<document task="tsk_1">
# Why
</document>

## Brief

Wanted:
- One route
- One table

Not wanted:
- A cache

<document task="tsk_2">
# Dev

How.
</document>

## Criteria

- [x] crt_2: It answers (proven by art_1)
- [x] crt_3: It reads well (met, as the user says)
- [ ] crt_4: It refuses
  the others
### Of Share a ride (tsk_1)
- [ ] crt_1: Both apps show it

## Sub-tasks

- tsk_4 "Routes": todo
  Waits for: "Rows" (tsk_5, blocked)
  Folder: api (/work/api)
  Criteria: 1 of 2 met
  What the app asks.
  Two routes.
- tsk_5 "Rows": blocked, because: No key yet
  - tsk_6 "Index": unknown

## Artefacts

- art_1 "run.txt", version 2: /data/1.txt
- art_2 "Mockups", version 1: https://figma.com/1

## Pull requests

- hubloo/api#42 "Share": https://github.com/hubloo/api/pull/42

## Comments of the user

- 2026-12-22 09:30:00: Ready
  to go
`, res.Output)
}

func TestReadTaskSaysWhatATaskLacks(t *testing.T) {
	it := &hubloov1.Task{Id: "tsk_1", Title: "Share a ride", Status: hubloov1.TaskStatus_TASK_STATUS_TODO}
	agents := mocks.NewAgents(t)
	agents.EXPECT().Read(mock.Anything, by, "").Return(&taskservice.Reading{
		Task: it, Revision: 1, Space: "Home", Tree: task.NewTree([]*hubloov1.Task{it}),
	}, nil)

	res, err := call(t, agents, "read_task", `{}`)

	require.NoError(t, err)
	assert.Contains(t, res.Output, "- Path: Home > Share a ride\n- Folders: none\n- Waits for: none\n")
	assert.Contains(t, res.Output, "## Description\n\nNone.\n")
	assert.Contains(t, res.Output, "## Brief\n\nNot written yet.\n")
	for _, section := range []string{"Briefs of the tasks above", "Criteria", "Sub-tasks", "Artefacts", "Pull requests", "Comments of the user"} {
		assert.Contains(t, res.Output, "## "+section+"\n\nNone.\n")
	}
}

func TestReadTaskTellsAChatItsFolders(t *testing.T) {
	it := &hubloov1.Task{Id: "tsk_1", Title: "Share a ride"}
	reading := &taskservice.Reading{Task: it, Space: "Home", Tree: task.NewTree([]*hubloov1.Task{it}), Folder: "/work/api"}
	agents := mocks.NewAgents(t)
	agents.EXPECT().Read(mock.Anything, by, "").Return(reading, nil)

	res, err := call(t, agents, "read_task", `{}`)

	require.NoError(t, err)
	assert.Contains(t, res.Output, "- This chat works for the folder /work/api: name it so, never the worksite you are in\n- Waits for: none\n")

	reading.OtherFolders = []string{"/work/app", "/work/site"}
	res, err = call(t, agents, "read_task", `{}`)
	require.NoError(t, err)
	assert.Contains(t, res.Output, "never the worksite you are in\n- You can also read /work/app, /work/site, but change nothing there: "+
		"they hold the uncommitted work of the user, and a change in one of them is a sub-task of its own\n- Waits for: none\n")
}

func TestTheToolsWriteWhatTheAgentGives(t *testing.T) {
	title, description, status := "Dev", "", hubloov1.TaskStatus_TASK_STATUS_REVIEW
	stuck, reason := hubloov1.TaskStatus_TASK_STATUS_BLOCKED, "No key yet"
	for name, c := range map[string]struct {
		tool, input string
		expect      func(m *mocks.Agents_Expecter)
		want        string
	}{
		"a task": {"update_task", `{"task_id":"tsk_2","revision":3,"title":"Dev","description":"","status":"review","folders":["/work/api"],` +
			`"waits_for":[],"criteria":[{"text":"It answers"},{"id":"crt_1","text":"It opens"}]}`, func(m *mocks.Agents_Expecter) {
			m.Update(mock.Anything, by, taskservice.Change{
				TaskID: "tsk_2", Revision: 3, Title: &title, Description: &description, Status: &status, Folders: &[]string{"/work/api"},
				WaitsFor: &[]string{}, Criteria: []taskservice.Criterion{{Text: "It answers"}, {ID: "crt_1", Text: "It opens"}},
			}).Return(5, nil)
		}, "The task is changed. It is at revision 5."},
		"only what is given": {"update_task", `{"title":"Dev","revision":1}`, func(m *mocks.Agents_Expecter) {
			m.Update(mock.Anything, by, taskservice.Change{Revision: 1, Title: &title, Criteria: []taskservice.Criterion{}}).Return(2, nil)
		}, "The task is changed. It is at revision 2."},
		"what blocks it": {"update_task", `{"status":"blocked","blocked_reason":"No key yet"}`, func(m *mocks.Agents_Expecter) {
			m.Update(mock.Anything, by, taskservice.Change{Status: &stuck, BlockedReason: &reason, Criteria: []taskservice.Criterion{}}).Return(3, nil)
		}, "The task is changed. It is at revision 3."},
		"a brief": {
			"write_brief", `{"revision":1,"document":"# Why","wants":["Live"],"not_wants":["An account"],"criteria":[{"text":"It opens"}]}`,
			func(m *mocks.Agents_Expecter) {
				m.WriteIntention(mock.Anything, by, taskservice.IntentionChange{
					Revision: 1, Intention: task.Intention{Document: "# Why", Wants: []string{"Live"}, NotWants: []string{"An account"}},
					Criteria: []taskservice.Criterion{{Text: "It opens"}},
				}).Return(3, nil)
			}, "The brief is written. The task is at revision 3.",
		},
		"sub-tasks": {
			"add_subtasks", `{"subtasks":[{"key":"rows","title":"Rows"},{"title":"Routes","description":"Two","document":"# Routes",` +
				`"wants":["One"],"not_wants":["Three"],"criteria":["It answers"],"folder":"/work/api","waits_for":["rows"]}]}`,
			func(m *mocks.Agents_Expecter) {
				m.AddSubtasks(mock.Anything, by, "", []taskservice.Subtask{
					{Key: "rows", Title: "Rows"},
					{
						Title: "Routes", Description: "Two", Criteria: []string{"It answers"}, Folder: "/work/api", WaitsFor: []string{"rows"},
						Intention: task.Intention{Document: "# Routes", Wants: []string{"One"}, NotWants: []string{"Three"}},
					},
				}).Return([]*hubloov1.Task{{Id: "tsk_4", Title: "Rows"}, {Id: "tsk_5", Title: "Routes"}}, nil)
			}, "The sub-tasks are added:\n- tsk_4 \"Rows\"\n- tsk_5 \"Routes\"\n",
		},
		"a file": {"add_artefact", `{"path":"/tmp/shot.png","name":"Shot"}`, func(m *mocks.Agents_Expecter) {
			m.AddArtefact(mock.Anything, by, taskservice.Addition{Path: "/tmp/shot.png", Name: "Shot"}).
				Return(&hubloov1.Artefact{Id: "art_1", Name: "Shot.png", Version: 2, Path: "/data/1.png"}, nil)
		}, `The artefact art_1 "Shot.png" is added, version 2: /data/1.png`},
		"a link": {"add_artefact", `{"url":"https://figma.com/1"}`, func(m *mocks.Agents_Expecter) {
			m.AddArtefact(mock.Anything, by, taskservice.Addition{URL: "https://figma.com/1"}).
				Return(&hubloov1.Artefact{Id: "art_2", Name: "figma.com", Version: 1, Url: "https://figma.com/1"}, nil)
		}, `The artefact art_2 "figma.com" is added, version 1: https://figma.com/1`},
		"a proof": {"prove_criterion", `{"criterion_id":"crt_1","artefact_id":"art_1"}`, func(m *mocks.Agents_Expecter) {
			m.ProveCriterion(mock.Anything, by, "crt_1", "art_1").
				Return(&hubloov1.Task{Title: "Dev", Criteria: []*hubloov1.TaskCriterion{{Done: true}, {}}}, nil)
		}, `The criterion is proven: 1 of 2 criteria of "Dev" are met.`},
		"a pull request": {"record_pull_request", `{"url":"https://github.com/hubloo/api/pull/42","title":"Share"}`, func(m *mocks.Agents_Expecter) {
			m.RecordPullRequest(mock.Anything, by, "", "https://github.com/hubloo/api/pull/42", "Share").
				Return(&hubloov1.TaskPullRequest{Repository: "hubloo/api", Number: 42}, nil)
		}, "The pull request hubloo/api#42 is linked to the task."},
	} {
		t.Run(name, func(t *testing.T) {
			agents := mocks.NewAgents(t)
			c.expect(agents.EXPECT())

			res, err := call(t, agents, c.tool, c.input)

			require.NoError(t, err)
			assert.False(t, res.IsError)
			assert.Equal(t, c.want, res.Output)
		})
	}
}

func TestAddFoldersSaysWhatBecameOfEachFolder(t *testing.T) {
	const input = `{"task_id":"tsk_2","folders":["/work/api"]}`
	it := &hubloov1.Task{Id: "tsk_2", Title: "Migration"}
	api, app := &hubloov1.TaskFolder{Name: "api", Path: "/work/api"}, &hubloov1.TaskFolder{Name: "app", Path: "/work/app"}
	for name, c := range map[string]struct {
		added *taskservice.FoldersAdded
		want  string
	}{
		"all added": {
			&taskservice.FoldersAdded{Task: it, Added: []*hubloov1.TaskFolder{api, app}},
			"Added to \"Migration\":\n- api (/work/api)\n- app (/work/app)\n",
		},
		"some left out": {
			&taskservice.FoldersAdded{
				Task: it, Added: []*hubloov1.TaskFolder{api}, Held: []*hubloov1.TaskFolder{app},
				LeftOut: []string{`there is no folder at "/gone"`, `"/notes" is in no git repository`},
			},
			"Added to \"Migration\":\n- api (/work/api)\nIt had already:\n- app (/work/app)\n" +
				"Left out:\n- there is no folder at \"/gone\"\n- \"/notes\" is in no git repository\n",
		},
		"none added": {
			&taskservice.FoldersAdded{Task: it, LeftOut: []string{`there is no folder at "/gone"`}},
			"Nothing was added to \"Migration\".\nLeft out:\n- there is no folder at \"/gone\"\n",
		},
	} {
		t.Run(name, func(t *testing.T) {
			agents := mocks.NewAgents(t)
			agents.EXPECT().AddFolders(mock.Anything, small, "tsk_2", []string{"/work/api"}).Return(c.added, nil)

			res, err := callAs(t, agents, panel, "add_folders", input)

			require.NoError(t, err)
			assert.False(t, res.IsError)
			assert.Equal(t, c.want, res.Output)
		})
	}
}

func TestTheSmallChatAloneMayAddFolders(t *testing.T) {
	for role := range hubloov1.TaskRole_name {
		if hubloov1.TaskRole(role) == panel {
			continue
		}
		_, err := callAs(t, mocks.NewAgents(t), hubloov1.TaskRole(role), "add_folders", `{"folders":["/work/api"]}`)
		require.ErrorIs(t, err, agenttools.ErrUnknownTool, hubloov1.TaskRole(role))
	}
}

func TestARefusalIsReadAndAFailureIsNot(t *testing.T) {
	broken := errors.New("disk full")
	for _, c := range []struct {
		err  error
		want string
	}{
		{fmt.Errorf("%w: the task changed", taskservice.ErrRefused), "Refused: the task changed."},
		{fmt.Errorf("%w: the title is empty", taskservice.ErrInvalidArgument), "Refused: the title is empty."},
		{broken, ""},
	} {
		agents := mocks.NewAgents(t)
		agents.EXPECT().Update(mock.Anything, mock.Anything, mock.Anything).Return(0, c.err)

		res, err := call(t, agents, "update_task", `{"title":"Dev"}`)

		if c.want == "" {
			require.ErrorIs(t, err, broken)
			continue
		}
		require.NoError(t, err)
		assert.Equal(t, agenttools.Result{Output: c.want, IsError: true}, res)
	}
}

func TestUpdateTaskRefusesAStatusItDoesNotKnow(t *testing.T) {
	_, err := call(t, mocks.NewAgents(t), "update_task", `{"status":"finished"}`)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.ErrorContains(t, err, "todo, running, blocked, review and done")
}
