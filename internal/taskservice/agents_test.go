package taskservice_test

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/task/osfs"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskservice"
)

// folders are the folders of the machine the agents may name, by their path.
type folders map[string]*hubloov1.InspectFolderResponse

func (f folders) Inspect(_ context.Context, folder string, _ bool) (*hubloov1.InspectFolderResponse, error) {
	if folder == "/asleep" {
		return nil, errors.New("git took too long")
	}
	if found := f[folder]; found != nil {
		return found, nil
	}
	return &hubloov1.InspectFolderResponse{Path: folder}, nil
}

// tree is a task cut in two, one sub-task of which is cut again, beside another task of the space.
type tree struct {
	*harness
	agents                         taskservice.Agents
	top, dev, model, design, other string
}

func plant(t *testing.T) *tree {
	t.Helper()
	h := setUp(t)
	top := h.create("", "Share a ride")
	dev := h.create(top, "Dev")
	return &tree{
		harness: h, top: top, dev: dev, model: h.create(dev, "Model"), design: h.create(top, "Design"), other: h.create("", "Other"),
		agents: taskservice.NewAgents(h.store, h.bus, osfs.New(h.root), folders{
			"/work/api":  {Path: "/work/api", Exists: true, IsRepo: true, Remote: "github.com/hubloo/api"},
			"/work/link": {Path: "/work/api", Exists: true, IsRepo: true, Remote: "github.com/hubloo/api"},
			"/work/app/mac": {
				Path: "/work/app/mac", Exists: true, IsRepo: true, Remote: "github.com/hubloo/app", Place: "mac",
			},
			"/work/app/web": {
				Path: "/work/app/web", Exists: true, IsRepo: true, Remote: "github.com/hubloo/app", Place: "web",
			},
		}, zerolog.New(h.logs)),
	}
}

// as returns the agent of a new session of a task.
func (h *tree) as(taskID string, role hubloov1.TaskRole) taskservice.Agent {
	h.t.Helper()
	return taskservice.Agent{UserID: h.user, SessionID: h.session(taskID, role, 1), TaskID: taskID, Role: role}
}

func (h *tree) read(by taskservice.Agent, taskID string) *taskservice.Reading {
	h.t.Helper()
	reading, err := h.agents.Read(h.t.Context(), by, taskID)
	require.NoError(h.t, err)
	return reading
}

// gives sets the folders of a task, as the user does on its page.
func (h *tree) gives(taskID string, folders ...*hubloov1.TaskFolder) {
	h.t.Helper()
	_, err := h.UpdateTask(h.t.Context(), h.user, &hubloov1.UpdateTaskRequest{TaskId: taskID, Folders: &hubloov1.TaskFolders{Folders: folders}})
	require.NoError(h.t, err)
}

// refuses checks that err is a refusal whose reason holds words.
func refuses(t *testing.T, err error, words string) {
	t.Helper()
	require.Error(t, err)
	reason, ok := taskservice.Reason(err)
	require.True(t, ok, "%v says nothing to the agent", err)
	assert.Contains(t, reason, words)
	assert.NotContains(t, reason, "TASK_REFUSED")
	assert.NotContains(t, reason, "INVALID_ARGUMENT")
}

func ptr[T any](v T) *T { return &v }

func TestAnAgentReadsEverythingATaskHolds(t *testing.T) {
	h := plant(t)
	by := h.as(h.model, worker)
	for id, document := range map[string]string{h.top: "# Why share", h.dev: "# How", h.model: "# The rows"} {
		_, err := h.agents.WriteIntention(t.Context(), h.as(h.top, chat), taskservice.IntentionChange{
			TaskID: id, Revision: 1, Intention: task.Intention{Document: document, Wants: []string{"Live"}},
		})
		require.NoError(t, err)
	}
	h.upload(h.top, "map.png", "png", "")
	_, err := h.AddComment(t.Context(), h.user, &hubloov1.AddCommentRequest{TaskId: h.model, Text: "Hello"})
	require.NoError(t, err)

	reading := h.read(by, "")

	assert.Equal(t, "Model", reading.Task.GetTitle())
	assert.EqualValues(t, 2, reading.Revision)
	assert.Equal(t, "# The rows", reading.Document)
	assert.Equal(t, []string{"Live"}, reading.Task.GetWants())
	assert.Equal(t, "Home", reading.Space)
	require.Len(t, reading.Above, 2)
	assert.Equal(t, "Share a ride", reading.Above[0].Task.GetTitle())
	assert.Equal(t, "# Why share", reading.Above[0].Document)
	assert.Equal(t, "# How", reading.Above[1].Document)
	require.Len(t, reading.Artefacts, 1)
	assert.FileExists(t, reading.Artefacts[0].GetPath())
	require.Len(t, reading.Comments, 1)
	assert.Len(t, h.read(by, h.top).Tree.Subtasks(h.top), 2)
	assert.Equal(t, h.design, h.read(by, h.design).Task.GetId())
}

func TestAnAgentReachesTheTreeOfItsTaskAlone(t *testing.T) {
	h := plant(t)
	by := h.as(h.dev, chat)
	c, err := h.AddCriterion(t.Context(), h.user, &hubloov1.AddCriterionRequest{TaskId: h.other, Text: "Met"})
	require.NoError(t, err)
	link, err := h.AddLink(t.Context(), h.user, &hubloov1.AddLinkRequest{TaskId: h.other, Url: "https://hubloo.com"})
	require.NoError(t, err)
	own, err := h.AddCriterion(t.Context(), h.user, &hubloov1.AddCriterionRequest{TaskId: h.dev, Text: "Met"})
	require.NoError(t, err)
	h.changes()

	for _, taskID := range []string{h.other, "tsk_gone"} {
		_, err := h.agents.Read(t.Context(), by, taskID)
		refuses(t, err, "there is no task")
		_, err = h.agents.Update(t.Context(), by, taskservice.Change{TaskID: taskID, Status: running.Enum()})
		refuses(t, err, "there is no task")
		_, err = h.agents.WriteIntention(t.Context(), by, taskservice.IntentionChange{
			TaskID: taskID, Revision: 1, Intention: task.Intention{Document: "Why"},
		})
		refuses(t, err, "there is no task")
		_, err = h.agents.AddSubtasks(t.Context(), by, taskID, []taskservice.Subtask{{Title: "Sub"}})
		refuses(t, err, "there is no task")
		_, err = h.agents.RecordPullRequest(t.Context(), by, taskID, "https://github.com/hubloo/api/pull/1", "Share")
		refuses(t, err, "there is no task")
	}
	_, err = h.agents.ProveCriterion(t.Context(), by, c.GetId(), link.GetId())
	refuses(t, err, "there is no criterion")
	_, err = h.agents.ProveCriterion(t.Context(), by, own.GetId(), link.GetId())
	refuses(t, err, "there is no artefact")
	_, err = h.agents.Update(t.Context(), by, taskservice.Change{WaitsFor: &[]string{h.other}})
	refuses(t, err, "cannot wait")
	assert.Empty(t, h.changes())

	require.NoError(t, h.DeleteTask(t.Context(), h.user, h.top))
	for name, call := range map[string]func() error{
		"read": func() error { _, err := h.agents.Read(t.Context(), by, ""); return err },
		"artefact": func() error {
			_, err := h.agents.AddArtefact(t.Context(), by, taskservice.Addition{URL: "x"})
			return err
		},
		"prove": func() error { _, err := h.agents.ProveCriterion(t.Context(), by, "crt", "art"); return err },
		"folder": func() error {
			_, err := h.agents.Update(t.Context(), by, taskservice.Change{Folders: &[]string{}})
			return err
		},
	} {
		t.Run(name, func(t *testing.T) { refuses(t, call(), "the user deleted it") })
	}
}

func TestAnAgentChangesATask(t *testing.T) {
	h := plant(t)
	by := h.as(h.top, chat)
	met, err := h.AddCriterion(t.Context(), h.user, &hubloov1.AddCriterionRequest{TaskId: h.dev, Text: "It opens"})
	require.NoError(t, err)
	kept, err := h.AddCriterion(t.Context(), h.user, &hubloov1.AddCriterionRequest{TaskId: h.dev, Text: "It closes"})
	require.NoError(t, err)
	for _, c := range []*hubloov1.TaskCriterion{met, kept} {
		_, err = h.UpdateCriterion(t.Context(), h.user, &hubloov1.UpdateCriterionRequest{TaskId: h.dev, CriterionId: c.GetId(), Done: proto.Bool(true)})
		require.NoError(t, err)
	}
	h.changes()
	before := h.read(by, h.dev).Revision

	revision, err := h.agents.Update(t.Context(), by, taskservice.Change{
		TaskID: h.dev, Revision: before, Title: ptr("Development"), Description: ptr(" The code. "), Status: running.Enum(),
		WaitsFor: &[]string{h.design},
		Criteria: []taskservice.Criterion{
			{ID: met.GetId(), Text: "It opens without an account"}, {ID: kept.GetId(), Text: " It closes "}, {Text: "The tests pass"},
		},
	})

	require.NoError(t, err)
	assert.Equal(t, []string{h.dev}, h.changes())
	reading := h.read(by, h.dev)
	assert.Equal(t, revision, reading.Revision)
	assert.Greater(t, revision, before)
	assert.Equal(t, "Development", reading.Task.GetTitle())
	assert.Equal(t, "The code.", reading.Task.GetDescription())
	assert.Equal(t, []string{h.design}, reading.Task.GetWaitsForIds())
	assert.Equal(t, running, h.status(h.top), "the tasks above follow")
	criteria := reading.Task.GetCriteria()
	require.Len(t, criteria, 3)
	assert.Equal(t, "It opens without an account", criteria[0].GetText())
	assert.False(t, criteria[0].GetDone(), "other words are to be proven again")
	assert.True(t, criteria[1].GetDone(), "the same words stay met")
	assert.Equal(t, "The tests pass", criteria[2].GetText())

	// Where the task stands needs no revision.
	_, err = h.agents.Update(t.Context(), by, taskservice.Change{TaskID: h.dev, Status: review.Enum(), WaitsFor: &[]string{}})
	require.NoError(t, err)
	assert.Empty(t, h.read(by, h.dev).Task.GetWaitsForIds())
}

func TestAnAgentSaysWhatBlocksATask(t *testing.T) {
	h := plant(t)
	by := h.as(h.top, chat)
	update := func(change taskservice.Change) error {
		change.TaskID = h.dev
		_, err := h.agents.Update(t.Context(), by, change)
		return err
	}

	refuses(t, update(taskservice.Change{Status: blocked.Enum()}), "say what blocks")
	refuses(t, update(taskservice.Change{Status: blocked.Enum(), BlockedReason: ptr(" ")}), "say what blocks")
	refuses(t, update(taskservice.Change{BlockedReason: ptr("The schematic is missing.")}), "is not blocked")
	assert.Equal(t, todo, h.status(h.dev))

	require.NoError(t, update(taskservice.Change{Status: blocked.Enum(), BlockedReason: ptr(" The schematic\nis missing. ")}))
	assert.Equal(t, "The schematic is missing.", h.read(by, h.dev).Task.GetBlockedReason())
	require.NoError(t, update(taskservice.Change{BlockedReason: ptr("The supplier has it.")}))
	assert.Equal(t, "The supplier has it.", h.read(by, h.dev).Task.GetBlockedReason())

	require.NoError(t, update(taskservice.Change{Status: todo.Enum()}))
	assert.Empty(t, h.read(by, h.dev).Task.GetBlockedReason())
}

func TestAnAgentNeverWritesOverATextItDidNotRead(t *testing.T) {
	h := plant(t)
	by := h.as(h.top, chat)
	in := taskservice.IntentionChange{Intention: task.Intention{Document: "# Why"}}

	_, err := h.agents.WriteIntention(t.Context(), by, in)
	refuses(t, err, "the revision is missing")
	in.Revision = h.read(by, "").Revision
	_, err = h.UpdateTask(t.Context(), h.user, &hubloov1.UpdateTaskRequest{TaskId: h.top, Description: proto.String("Changed by the user")})
	require.NoError(t, err)
	_, err = h.agents.WriteIntention(t.Context(), by, in)
	refuses(t, err, "changed since you read it")
	_, err = h.agents.Update(t.Context(), by, taskservice.Change{Revision: in.Revision, Title: ptr("Mine")})
	refuses(t, err, "changed since you read it")
	assert.Equal(t, "Share a ride", h.page(h.top).GetTask().GetTitle())

	in.Revision = h.read(by, "").Revision
	h.set(h.dev, running)
	revision, err := h.agents.WriteIntention(t.Context(), by, in)
	require.NoError(t, err, "a status that moves changes no text")
	_, err = h.agents.Update(t.Context(), by, taskservice.Change{Revision: revision, Title: ptr("Share a ride, live")})
	require.NoError(t, err, "the agent goes on from what it wrote")
}

func TestAnAgentWritesTheIntention(t *testing.T) {
	h := plant(t)
	by := h.as(h.top, chat)
	h.changes()

	_, err := h.agents.WriteIntention(t.Context(), by, taskservice.IntentionChange{
		Revision: 1,
		Intention: task.Intention{
			Document: "\n# Why\n", Wants: []string{" Share\n live "}, NotWants: []string{"An account"},
		},
		Criteria: []taskservice.Criterion{{Text: "The link opens"}},
	})

	require.NoError(t, err)
	assert.Equal(t, []string{h.top}, h.changes())
	document, err := h.GetIntention(t.Context(), h.user, h.top)
	require.NoError(t, err)
	assert.Equal(t, "# Why", document)
	it := h.page(h.top).GetTask()
	assert.True(t, it.GetHasIntention())
	assert.Equal(t, []string{"Share live"}, it.GetWants(), "a line is one line")
	assert.Equal(t, []string{"An account"}, it.GetNotWants())
	require.Len(t, it.GetCriteria(), 1)
	for words, in := range map[string]task.Intention{
		"the document of the intention is empty": {Wants: []string{"Share"}},
		"the line of what is wanted is empty":    {Document: "Why", Wants: []string{" "}},
		"the line of what is not wanted is long": {Document: "Why", NotWants: []string{strings.Repeat("é", taskservice.MaxTitle+1)}},
	} {
		_, err = h.agents.WriteIntention(t.Context(), by, taskservice.IntentionChange{Revision: 3, Intention: in})
		refuses(t, err, words)
	}
	_, err = h.GetIntention(t.Context(), h.user, "tsk_gone")
	require.ErrorIs(t, err, task.ErrNotFound)
}

func TestAnAgentOfAnExecutionChangesOnlyWhatIsItsOwn(t *testing.T) {
	h := plant(t)
	busy, chief := h.as(h.dev, worker), h.as(h.top, orchestrator)

	_, err := h.agents.Update(t.Context(), busy, taskservice.Change{TaskID: h.design, Status: running.Enum()})
	refuses(t, err, "is not yours")
	_, err = h.agents.WriteIntention(t.Context(), busy, taskservice.IntentionChange{
		TaskID: h.top, Revision: 1, Intention: task.Intention{Document: "Mine"},
	})
	refuses(t, err, "is not yours")
	_, err = h.agents.Update(t.Context(), busy, taskservice.Change{Status: review.Enum()})
	refuses(t, err, "you do not set where your task stands")
	_, err = h.agents.Update(t.Context(), chief, taskservice.Change{TaskID: h.dev, Status: done.Enum()})
	refuses(t, err, "you do not set a task done")
	execution := &taskrun.Execution{TaskID: h.top, State: hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_RUNNING}
	require.NoError(t, h.store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
		return tx.Executions().Create(ctx, h.user, execution)
	}))
	_, err = h.agents.Update(t.Context(), chief, taskservice.Change{TaskID: h.design, Status: running.Enum()})
	refuses(t, err, "while the execution runs: start_subtasks")
	assert.Equal(t, todo, h.status(h.design))
	execution.State = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_ENDED
	require.NoError(t, h.store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
		return tx.Executions().Save(ctx, h.user, execution)
	}))
	_, err = h.agents.Update(t.Context(), chief, taskservice.Change{TaskID: h.design, Status: running.Enum()})
	require.NoError(t, err, "once it is over, it does what the user asks")

	_, err = h.agents.WriteIntention(t.Context(), busy, taskservice.IntentionChange{
		Revision: 1, Intention: task.Intention{Document: "Decided: one table"},
	})
	require.NoError(t, err)
	_, err = h.agents.Update(t.Context(), chief, taskservice.Change{TaskID: h.dev, Status: running.Enum()})
	require.NoError(t, err)
	_, err = h.agents.Update(t.Context(), h.as(h.top, panel), taskservice.Change{TaskID: h.dev, Status: done.Enum()})
	require.NoError(t, err, "the user asks the small chat for it")
}

func TestAnAgentCutsATask(t *testing.T) {
	h := plant(t)
	by := h.as(h.top, chat)
	h.set(h.top, done)
	h.changes()

	added, err := h.agents.AddSubtasks(t.Context(), by, "", []taskservice.Subtask{
		{
			Key: "routes", Title: "Routes", Description: "What the app asks", Folder: "/work/api", WaitsFor: []string{"rows", h.design},
			Intention: task.Intention{Document: "# Routes", Wants: []string{"One route"}}, Criteria: []string{"It answers", "It refuses"},
		},
		{Key: "rows", Title: "Rows"},
		{Title: "Check it all", WaitsFor: []string{"routes"}},
	})

	require.NoError(t, err)
	require.Len(t, added, 3)
	assert.Equal(t, []string{h.top}, h.changes())
	assert.Equal(t, todo, h.status(h.top), "a task done gets something to do")
	subtasks := h.read(by, "").Tree.Subtasks(h.top)
	require.Len(t, subtasks, 5)
	routes, rows, check := subtasks[2], subtasks[3], subtasks[4]
	assert.Equal(t, added[0].GetId(), routes.GetId())
	assert.Equal(t, "What the app asks", routes.GetDescription())
	assert.ElementsMatch(t, []string{rows.GetId(), h.design}, routes.GetWaitsForIds())
	assert.Equal(t, []string{routes.GetId()}, check.GetWaitsForIds())
	require.Len(t, routes.GetFolders(), 1)
	assert.Equal(t, "github.com/hubloo/api", routes.GetFolders()[0].GetRemote())
	assert.Equal(t, "api", routes.GetFolders()[0].GetName())
	assert.Len(t, routes.GetCriteria(), 2)
	assert.Equal(t, []string{"One route"}, routes.GetWants())
	assert.Equal(t, "# Routes", h.read(by, routes.GetId()).Document)
	assert.False(t, rows.GetHasIntention())

	_, err = h.agents.AddSubtasks(t.Context(), by, rows.GetId(), []taskservice.Subtask{{Title: "Deeper"}})
	require.NoError(t, err)
	assert.Len(t, h.read(by, rows.GetId()).Tree.Subtasks(rows.GetId()), 1)
}

func TestASubtaskWithoutAFolderTakesTheOnlyOneOfItsTask(t *testing.T) {
	h := plant(t)
	by := h.as(h.top, panel)
	api := &hubloov1.TaskFolder{Name: "api", Path: "/work/api", Remote: "github.com/hubloo/api"}
	mac := &hubloov1.TaskFolder{Name: "mac", Path: "/work/app/mac", Remote: "github.com/hubloo/app", Place: "mac"}
	adds := func(subtasks ...taskservice.Subtask) ([]*hubloov1.Task, error) {
		return h.agents.AddSubtasks(t.Context(), by, "", subtasks)
	}

	added, err := adds(taskservice.Subtask{Title: "Before"})
	require.NoError(t, err)
	assert.Empty(t, added[0].GetFolders(), "the task has none to give")

	h.gives(h.top, api)
	added, err = adds(taskservice.Subtask{Title: "Rows"}, taskservice.Subtask{Title: "Routes"})
	require.NoError(t, err)
	for _, it := range added {
		held := h.page(it.GetId()).GetTask().GetFolders()
		require.Len(t, held, 1)
		assert.True(t, proto.Equal(api, held[0]))
	}

	h.gives(h.top, api, mac)
	_, err = adds(taskservice.Subtask{Title: "Named", Folder: "/work/api"}, taskservice.Subtask{Title: "Page"})
	refuses(t, err, `the sub-task "Page": "Share a ride" has several folders: name the one it is done in, among /work/api, /work/app/mac`)
	assert.Len(t, h.read(by, "").Tree.Subtasks(h.top), 5, "nothing is added")
	added, err = adds(taskservice.Subtask{Title: "Page", Folder: "/work/app/mac"})
	require.NoError(t, err)
	assert.True(t, proto.Equal(mac, added[0].GetFolders()[0]))
}

func TestACutIsWrittenWholeOrNotAtAll(t *testing.T) {
	h := plant(t)
	by := h.as(h.top, chat)
	h.changes()
	first := taskservice.Subtask{Key: "a", Title: "First"}

	for words, wrong := range map[string]taskservice.Subtask{
		"the title is empty":                     {Key: "b"},
		"is the one of another":                  {Key: "a", Title: "Second"},
		`"c", which names no task`:               {Title: "Second", WaitsFor: []string{"c"}},
		"never for one that cannot":              {Key: "b", Title: "Second", WaitsFor: []string{"b"}},
		"the document of the intention is empty": {Title: "Second", Intention: task.Intention{Wants: []string{"Share"}}},
		"the criterion is empty":                 {Title: "Second", Criteria: []string{" "}},
		"is not an absolute path":                {Title: "Second", Folder: "work/api"},
		"there is no folder at":                  {Title: "Second", Folder: "/work/api/gone"},
		"is no folder the user chose":            {Title: "Second", Folder: "/work/gone"},
		"the description is longer than":         {Title: "Second", Description: strings.Repeat("é", taskservice.MaxText+1)},
	} {
		_, err := h.agents.AddSubtasks(t.Context(), by, "", []taskservice.Subtask{first, wrong})
		refuses(t, err, words)
	}
	_, err := h.agents.AddSubtasks(t.Context(), by, "", []taskservice.Subtask{
		{Key: "a", Title: "First", WaitsFor: []string{"b"}}, {Key: "b", Title: "Second", WaitsFor: []string{"a"}},
	})
	refuses(t, err, "never for one that cannot")
	_, err = h.agents.AddSubtasks(t.Context(), by, "", nil)
	refuses(t, err, "no sub-task")
	_, err = h.agents.AddSubtasks(t.Context(), by, "", []taskservice.Subtask{{Title: "Second", Folder: "/asleep"}})
	require.ErrorContains(t, err, "git took too long")
	_, told := taskservice.Reason(err)
	assert.False(t, told, "a failure of the machine is not for the agent to mend")

	assert.Len(t, h.read(by, "").Tree.Subtasks(h.top), 2)
	assert.Empty(t, h.changes())
}

func TestTheFoldersAnAgentNames(t *testing.T) {
	h := plant(t)
	known := &hubloov1.TaskFolder{Name: "The API", Path: "/work/api", Remote: "github.com/hubloo/api"}
	h.gives(h.dev, known)
	h.gives(h.design, &hubloov1.TaskFolder{Name: "app", Path: "/work/app"})
	by := h.as(h.top, chat)
	var err error
	named := func(paths ...string) []*hubloov1.TaskFolder {
		t.Helper()
		_, err := h.agents.Update(t.Context(), by, taskservice.Change{Folders: &paths})
		require.NoError(t, err)
		return h.page(h.top).GetTask().GetFolders()
	}

	got := named("/work/link", "/work/api", "/work/app/mac")
	require.Len(t, got, 2, "a folder is known by its path")
	assert.True(t, proto.Equal(known, got[0]), "as the app named it")
	assert.Equal(t, "mac", got[1].GetPlace())
	assert.Empty(t, named())

	// In a worksite, the folders are those of the user.
	sessions := sessionsqlite.New(h.db)
	stored, err := sessions.Get(t.Context(), h.user, by.SessionID)
	require.NoError(t, err)
	stored.Cwd = "/work/app/web"
	stored.Worksite = &hubloov1.Worksite{Provider: "colony", Name: "env-1", Dir: "/colony/env-1/web"}
	require.NoError(t, sessions.Update(t.Context(), h.user, stored))
	assert.Equal(t, "/work/app/mac", named("/colony/env-1/mac")[0].GetPath())
	assert.Equal(t, "/work/api", named("/work/api")[0].GetPath())
	assert.Equal(t, "/work/app/web", named("/colony")[0].GetPath(), "a folder that holds the worksite is not one of the user")
	assert.Equal(t, "/work/app/web", h.read(by, "").Folder)
	assert.Empty(t, h.read(h.as(h.top, worker), "").Folder)
	assert.Empty(t, h.read(by, "").OtherFolders, "none of them is there")
	there, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	h.gives(h.model, &hubloov1.TaskFolder{Name: "model", Path: there})
	assert.Equal(t, []string{there}, h.read(by, h.dev).OtherFolders, "those of the task of the chat, whatever the one read")
	small := h.read(h.as(h.top, panel), "")
	assert.Equal(t, []string{there}, small.OtherFolders)
	assert.Empty(t, small.Folder)
	assert.Empty(t, h.read(h.as(h.top, orchestrator), "").OtherFolders)

	_, err = h.agents.Update(t.Context(), by, taskservice.Change{TaskID: h.design, Folders: &[]string{"/work/api", "/work/app/mac"}})
	refuses(t, err, "one folder at most")
	_, err = sessions.Delete(t.Context(), h.user, by.SessionID)
	require.NoError(t, err)
	_, err = h.agents.Update(t.Context(), by, taskservice.Change{Folders: &[]string{"/work/api"}})
	require.ErrorIs(t, err, session.ErrNotFound)
}

func TestAnAgentNamesOnlyTheFoldersTheUserGave(t *testing.T) {
	root, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	at := func(name string) string { return filepath.Join(root, name) }
	found := folders{}
	for _, name := range []string{"api/routes", "api-keys", "secret", "home/notes", "site/page"} {
		require.NoError(t, os.MkdirAll(at(name), 0o700))
	}
	require.NoError(t, os.Symlink(at("secret"), at("api/link")))
	require.NoError(t, os.Symlink(at("site"), at("shown")))
	for name, dir := range map[string]string{
		"api/routes": "api/routes", "api-keys": "api-keys", "secret": "secret", "api/link": "secret", "home/notes": "home/notes",
		"site/page": "site/page", "shown/page": "site/page", ".": ".",
	} {
		found[at(name)] = &hubloov1.InspectFolderResponse{Path: at(dir), Exists: true, IsRepo: true}
	}
	h := plant(t)
	agents := taskservice.NewAgents(h.store, h.bus, osfs.New(h.root), found, zerolog.Nop())
	h.gives(h.dev, &hubloov1.TaskFolder{Name: "api", Path: at("api")}, &hubloov1.TaskFolder{Name: "site", Path: at("shown")})
	h.gives(h.other, &hubloov1.TaskFolder{Name: "secret", Path: at("secret")})
	in := func(role hubloov1.TaskRole, cwd string) taskservice.Agent {
		t.Helper()
		by := h.as(h.top, role)
		sessions := sessionsqlite.New(h.db)
		sess, err := sessions.Get(t.Context(), h.user, by.SessionID)
		require.NoError(t, err)
		sess.Cwd = cwd
		require.NoError(t, sessions.Update(t.Context(), h.user, sess))
		return by
	}
	names := func(by taskservice.Agent, path string) error {
		_, err := agents.Update(t.Context(), by, taskservice.Change{Folders: &[]string{path}})
		_, cut := agents.AddSubtasks(t.Context(), by, "", []taskservice.Subtask{{Title: "Sub", Folder: path}})
		assert.Equal(t, err == nil, cut == nil, "every tool is held to the same")
		return err
	}

	user, small := in(chat, at("home")), in(panel, at("home"))
	for _, path := range []string{at("api"), at("api/routes"), at("shown/page"), at("site/page"), at("api") + "/../api/routes"} {
		require.NoError(t, names(user, path), path)
		require.NoError(t, names(small, path), path)
	}
	require.NoError(t, names(user, at("home/notes")), "the folder the chat works for is one the user chose")
	h.gives(h.top)
	for _, sub := range h.read(user, "").Tree.Subtasks(h.top)[2:] {
		h.gives(sub.GetId())
	}
	refuses(t, names(small, at("home/notes")), "add it with add_folders first")
	refuses(t, names(user, at("secret")), "ask them to add it on the page of the task, or in the small chat beside it")
	for _, path := range []string{at("secret"), at("api-keys"), at("api/link"), root, "/", at("api") + "/../secret", at("nowhere")} {
		for _, by := range []taskservice.Agent{user, small, in(orchestrator, at("api"))} {
			refuses(t, names(by, path), "is no folder the user chose")
		}
	}
	refuses(t, names(user, at("api/gone")), "there is no folder at")
	assert.Empty(t, h.page(h.top).GetTask().GetFolders())

	added, err := agents.AddFolders(t.Context(), small, "", []string{at("secret"), at("api-keys")})
	require.NoError(t, err)
	assert.Empty(t, added.LeftOut)
	assert.Equal(t, []string{at("secret"), at("api-keys")}, pathsOf(h.page(h.top).GetTask().GetFolders()))
	require.NoError(t, names(small, at("api-keys")), "the tasks hold it now")
	require.NoError(t, names(user, at("api-keys")), "and every agent may name it")
	refuses(t, names(user, at("home")+"-gone"), "is no folder the user chose")
}

func TestWhatAnAgentGetsWrongIsSaid(t *testing.T) {
	h := plant(t)
	by := h.as(h.top, chat)
	revision := h.read(by, "").Revision

	for words, change := range map[string]taskservice.Change{
		"nothing was given":        {},
		"the title is empty":       {Revision: revision, Title: ptr(" ")},
		"the status is unknown":    {Status: hubloov1.TaskStatus(42).Enum()},
		"has no criterion \"crt\"": {Revision: revision, Criteria: []taskservice.Criterion{{ID: "crt", Text: "Met"}}},
		"the criterion is empty":   {Revision: revision, Criteria: []taskservice.Criterion{{}}},
	} {
		_, err := h.agents.Update(t.Context(), by, change)
		refuses(t, err, words)
	}
}

func TestAnAgentAddsArtefacts(t *testing.T) {
	h := plant(t)
	by := h.as(h.model, reviewer)
	dir := t.TempDir()
	shot := filepath.Join(dir, "shot.png")
	require.NoError(t, os.WriteFile(shot, []byte("png"), 0o600))

	for _, c := range []struct{ name, want string }{
		{"", "shot.png"},
		{"The link, open", "The link, open.png"},
		{"Shot.PNG", "Shot.PNG"},
		{"The exports of src/index.ts", "The exports of src-index.ts.png"},
	} {
		added, err := h.agents.AddArtefact(t.Context(), by, taskservice.Addition{Path: shot, Name: c.name})
		require.NoError(t, err)
		assert.Equal(t, c.want, added.GetName())
		assert.Equal(t, h.top, added.GetTaskId())
		assert.Equal(t, hubloov1.ArtefactKind_ARTEFACT_KIND_IMAGE, added.GetKind())
		assert.NotEqual(t, shot, added.GetPath(), "the artefact is a copy, which outlives the file")
		content, err := os.ReadFile(added.GetPath())
		require.NoError(t, err)
		assert.Equal(t, "png", string(content))
	}
	link, err := h.agents.AddArtefact(t.Context(), by, taskservice.Addition{URL: "https://figma.com/file/1", Name: "Mockups"})
	require.NoError(t, err)
	assert.Equal(t, "Mockups", link.GetName())

	for words, add := range map[string]taskservice.Addition{
		"is not an absolute path": {Path: "shot.png"},
		"there is no file":        {Path: dir},
		"either the path":         {},
		"or a web address":        {Path: shot, URL: "https://figma.com"},
		"not a web address":       {URL: "ftp://figma.com"},
	} {
		_, err := h.agents.AddArtefact(t.Context(), by, add)
		refuses(t, err, words)
	}
}

func TestAnAgentProvesACriterion(t *testing.T) {
	h := plant(t)
	criteria := map[string]string{}
	for _, taskID := range []string{h.top, h.dev, h.model, h.design} {
		c, err := h.AddCriterion(t.Context(), h.user, &hubloov1.AddCriterionRequest{TaskId: taskID, Text: "Met"})
		require.NoError(t, err)
		criteria[taskID] = c.GetId()
	}
	proof := h.upload(h.top, "proof.txt", "ok", "")
	by := h.as(h.dev, worker)
	h.changes()

	for _, taskID := range []string{h.dev, h.top, h.model} {
		proven, err := h.agents.ProveCriterion(t.Context(), by, criteria[taskID], proof.GetId())
		require.NoError(t, err)
		assert.Equal(t, taskID, proven.GetId())
		c := h.page(taskID).GetTask().GetCriteria()[0]
		assert.True(t, c.GetDone())
		assert.Equal(t, proof.GetId(), c.GetProofArtefactId())
	}
	assert.Equal(t, []string{h.dev, h.top, h.model}, h.changes())
	_, err := h.agents.ProveCriterion(t.Context(), by, criteria[h.design], proof.GetId())
	refuses(t, err, "neither your task nor one above or under it")
	_, err = h.agents.ProveCriterion(t.Context(), h.as(h.dev, chat), criteria[h.design], proof.GetId())
	require.NoError(t, err)

	// The user takes it back, or keeps it while they write it otherwise.
	c, err := h.UpdateCriterion(t.Context(), h.user, &hubloov1.UpdateCriterionRequest{TaskId: h.dev, CriterionId: criteria[h.dev], Text: proto.String("Still met")})
	require.NoError(t, err)
	assert.Equal(t, proof.GetId(), c.GetProofArtefactId())
	c, err = h.UpdateCriterion(t.Context(), h.user, &hubloov1.UpdateCriterionRequest{TaskId: h.dev, CriterionId: criteria[h.dev], Done: proto.Bool(false)})
	require.NoError(t, err)
	assert.Empty(t, c.GetProofArtefactId())
}

func TestAnAgentRecordsAPullRequest(t *testing.T) {
	h := plant(t)
	by := h.as(h.top, orchestrator)
	h.changes()

	for _, title := range []string{"Share a ride", "Share a ride, live"} {
		recorded, err := h.agents.RecordPullRequest(t.Context(), by, "", " https://github.com/hubloo/api.go/pull/42/files?w=1 ", title)
		require.NoError(t, err)
		assert.Equal(t, "https://github.com/hubloo/api.go/pull/42", recorded.GetUrl())
	}

	assert.Equal(t, []string{h.top, h.top}, h.changes())
	recorded := h.page(h.top).GetTask().GetPullRequests()
	require.Len(t, recorded, 1)
	assert.Equal(t, "hubloo/api.go", recorded[0].GetRepository())
	assert.EqualValues(t, 42, recorded[0].GetNumber())
	assert.Equal(t, "Share a ride, live", recorded[0].GetTitle())
	for _, address := range []string{
		"", "hubloo/api#42", "http://github.com/hubloo/api/pull/42", "https://github.com/hubloo/api/issues/42",
		"https://github.com/hubloo/api/pull/0", "https://github.com/hubloo/api/pull/42x",
	} {
		_, err := h.agents.RecordPullRequest(t.Context(), by, "", address, "Share")
		refuses(t, err, "is not the address of a pull request")
	}
	_, err := h.agents.RecordPullRequest(t.Context(), by, "", "https://github.com/hubloo/api/pull/99999999999", "Share")
	refuses(t, err, "no pull request")
	_, err = h.agents.RecordPullRequest(t.Context(), by, "", "https://github.com/hubloo/api/pull/42", "")
	refuses(t, err, "the title is empty")
}

func TestAFileTooLargeIsSaidToTheAgent(t *testing.T) {
	refuses(t, taskservice.ErrFileTooLarge, "4 GB")
}

// failing are the tables an agent reads or writes, each taken away in turn.
func TestTheFailuresOfTheStorageAreNotForTheAgent(t *testing.T) {
	for _, c := range []struct {
		name, trigger string
		call          func(h *tree, by taskservice.Agent) error
	}{
		{"the intention", "UPDATE ON tasks", func(h *tree, by taskservice.Agent) error {
			_, err := h.agents.WriteIntention(h.t.Context(), by, taskservice.IntentionChange{Revision: 1, Intention: task.Intention{Document: "Why"}})
			return err
		}},
		{"the task", "UPDATE ON tasks", func(h *tree, by taskservice.Agent) error {
			_, err := h.agents.Update(h.t.Context(), by, taskservice.Change{Status: running.Enum()})
			return err
		}},
		{"a criterion", "INSERT ON task_criteria", func(h *tree, by taskservice.Agent) error {
			_, err := h.agents.Update(h.t.Context(), by, taskservice.Change{Revision: 1, Criteria: []taskservice.Criterion{{Text: "Met"}}})
			return err
		}},
		{"a sub-task", "INSERT ON tasks", func(h *tree, by taskservice.Agent) error {
			_, err := h.agents.AddSubtasks(h.t.Context(), by, "", []taskservice.Subtask{{Title: "Sub"}})
			return err
		}},
		{"what a sub-task holds", "INSERT ON task_points", func(h *tree, by taskservice.Agent) error {
			_, err := h.agents.AddSubtasks(h.t.Context(), by, "", []taskservice.Subtask{{
				Title: "Sub", Intention: task.Intention{Document: "Why", Wants: []string{"Share"}},
			}})
			return err
		}},
		{"a pull request", "INSERT ON task_pull_requests", func(h *tree, by taskservice.Agent) error {
			_, err := h.agents.RecordPullRequest(h.t.Context(), by, "", "https://github.com/hubloo/api/pull/1", "Share")
			return err
		}},
	} {
		t.Run(c.name, func(t *testing.T) {
			h := plant(t)
			by := h.as(h.top, chat)
			refuseAll(t, h.db, c.trigger)

			err := c.call(h, by)

			require.ErrorContains(t, err, "refused")
			_, told := taskservice.Reason(err)
			assert.False(t, told)
			assert.Len(t, h.read(by, "").Tree.Subtasks(h.top), 2)
		})
	}
	h := plant(t)
	by := h.as(h.top, chat)
	require.NoError(t, h.db.Close())
	_, err := h.agents.Read(t.Context(), by, "")
	require.ErrorContains(t, err, "closed")
}

// refuseAll makes the database refuse every write a trigger names.
func refuseAll(t *testing.T, db *sql.DB, trigger string) {
	t.Helper()
	_, err := db.ExecContext(t.Context(), "CREATE TRIGGER refuse BEFORE "+trigger+" BEGIN SELECT RAISE(ABORT, 'refused'); END")
	require.NoError(t, err)
}
