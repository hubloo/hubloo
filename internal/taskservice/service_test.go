package taskservice_test

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/iotest"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/bus/memory"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/store"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/task/osfs"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskservice"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

const (
	todo    = hubloov1.TaskStatus_TASK_STATUS_TODO
	running = hubloov1.TaskStatus_TASK_STATUS_RUNNING
	blocked = hubloov1.TaskStatus_TASK_STATUS_BLOCKED
	review  = hubloov1.TaskStatus_TASK_STATUS_REVIEW
	done    = hubloov1.TaskStatus_TASK_STATUS_DONE
)

// harness is a TaskService on a database and a folder of its own, with a user and a space.
type harness struct {
	taskservice.TaskService
	t      *testing.T
	db     *sql.DB
	store  store.Store
	root   string
	user   string
	space  string
	events bus.Subscription
	bus    bus.Bus
	chats  *fakeChats
	logs   *bytes.Buffer
}

// fakeChats records the tasks whose chats it is asked to unlink, and answers that sessions were theirs.
type fakeChats struct {
	sessions          []string
	err               error
	unlinked, stopped []string
}

func (c *fakeChats) Unlink(
	ctx context.Context, tx store.Tx, userID string, taskIDs []string,
) ([]string, []*hubloov1.Event, error) {
	if c.err != nil {
		return nil, nil, c.err
	}
	c.unlinked = append(c.unlinked, taskIDs...)
	var events []*hubloov1.Event
	for _, id := range c.sessions {
		e := &hubloov1.Event{Change: &hubloov1.Event_Session{Session: &hubloov1.Session{Id: id}}}
		if _, err := tx.Events().Append(ctx, userID, e); err != nil {
			return nil, nil, err
		}
		events = append(events, e)
	}
	return c.sessions, events, nil
}

func (c *fakeChats) StopBehind(_ string, sessionIDs []string) {
	c.stopped = append(c.stopped, sessionIDs...)
}

func setUp(t *testing.T) *harness {
	t.Helper()
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	h := &harness{t: t, db: db, root: filepath.Join(t.TempDir(), "artefacts"), user: owner.ID, chats: &fakeChats{}, logs: &bytes.Buffer{}}
	h.start()
	space, err := h.CreateSpace(t.Context(), h.user, &hubloov1.CreateSpaceRequest{Name: "Home"})
	require.NoError(t, err)
	h.space = space.GetId()
	h.changes()
	return h
}

// start starts a service on the database and the folder, as a process that starts again does.
func (h *harness) start() {
	h.t.Helper()
	h.bus = memory.New(memory.Buffer)
	lc := fxtest.NewLifecycle(h.t)
	log := zerolog.New(h.logs)
	h.store = storesqlite.New(h.db, log)
	h.TaskService = taskservice.New(lc, h.store, h.bus, osfs.New(h.root), h.chats, log)
	lc.RequireStart()
	h.events = h.bus.Subscribe(h.user)
	h.t.Cleanup(h.events.Close)
}

// changes returns the tasks the events published since the last call name, "" for the space alone.
func (h *harness) changes() []string {
	h.t.Helper()
	var changed []string
	for {
		select {
		case frame := <-h.events.Frames():
			change := frame.GetEvent().GetTaskChanged()
			require.NotNil(h.t, change)
			changed = append(changed, change.GetTaskId())
		default:
			return changed
		}
	}
}

func (h *harness) create(parent, title string) string {
	h.t.Helper()
	made, err := h.CreateTask(h.t.Context(), h.user, &hubloov1.CreateTaskRequest{SpaceId: h.space, ParentId: parent, Title: title})
	require.NoError(h.t, err)
	return made.GetId()
}

func (h *harness) set(taskID string, status hubloov1.TaskStatus) {
	h.t.Helper()
	_, err := h.UpdateTask(h.t.Context(), h.user, &hubloov1.UpdateTaskRequest{TaskId: taskID, Status: status.Enum()})
	require.NoError(h.t, err)
}

func (h *harness) page(taskID string) *hubloov1.GetTaskResponse {
	h.t.Helper()
	page, err := h.GetTask(h.t.Context(), h.user, taskID)
	require.NoError(h.t, err)
	return page
}

func (h *harness) status(taskID string) hubloov1.TaskStatus {
	h.t.Helper()
	return h.page(taskID).GetTask().GetStatus()
}

func (h *harness) upload(taskID, name, content, command string) *hubloov1.Artefact {
	h.t.Helper()
	added, err := h.AddFile(h.t.Context(), h.user, taskservice.Upload{TaskID: taskID, Name: name, CommandID: command}, strings.NewReader(content))
	require.NoError(h.t, err)
	return added
}

// files returns the files on the disk.
func (h *harness) files() []string {
	h.t.Helper()
	found, err := filepath.Glob(filepath.Join(h.root, "*", "*"))
	require.NoError(h.t, err)
	return found
}

func TestTheSpacesOfAUser(t *testing.T) {
	h := setUp(t)
	work, err := h.CreateSpace(t.Context(), h.user, &hubloov1.CreateSpaceRequest{Name: "  Work "})
	require.NoError(t, err)
	assert.Equal(t, "Work", work.GetName())
	assert.Equal(t, []string{""}, h.changes())

	require.NoError(t, h.PlaceSpace(t.Context(), h.user, &hubloov1.PlaceSpaceRequest{SpaceId: work.GetId(), BeforeSpaceId: h.space}))
	renamed, err := h.UpdateSpace(t.Context(), h.user, &hubloov1.UpdateSpaceRequest{SpaceId: h.space, Name: "House"})
	require.NoError(t, err)
	assert.Equal(t, "House", renamed.GetName())

	spaces, err := h.ListSpaces(t.Context(), h.user)
	require.NoError(t, err)
	require.Len(t, spaces, 2)
	assert.Equal(t, "Work", spaces[0].GetName())
	assert.Equal(t, "House", spaces[1].GetName())
	assert.Equal(t, []string{"", ""}, h.changes())
}

func TestDeletingASpaceLeavesNothing(t *testing.T) {
	h := setUp(t)
	it := h.create("", "Task")
	h.upload(h.create(it, "Sub"), "a.txt", "a", "")
	require.Len(t, h.files(), 1)
	h.changes()

	require.NoError(t, h.DeleteSpace(t.Context(), h.user, h.space))

	assert.Empty(t, h.files())
	assert.Equal(t, []string{""}, h.changes())
	for _, table := range []string{"spaces", "tasks", "task_artefacts", "task_artefact_versions"} {
		var rows int
		require.NoError(t, h.db.QueryRowContext(t.Context(), "SELECT COUNT(*) FROM "+table).Scan(&rows))
		assert.Zero(t, rows, table)
	}
	_, err := h.ListTasks(t.Context(), h.user, h.space)
	require.ErrorIs(t, err, task.ErrSpaceNotFound)
	require.ErrorIs(t, h.DeleteSpace(t.Context(), h.user, h.space), task.ErrSpaceNotFound)
}

func TestACommandGivenAgainAppliesOnce(t *testing.T) {
	h := setUp(t)
	space := func() (proto.Message, error) {
		return h.CreateSpace(t.Context(), h.user, &hubloov1.CreateSpaceRequest{Name: "Work", CommandId: "cmd-space"})
	}
	it := h.create("", "Task")
	for name, call := range map[string]func() (proto.Message, error){
		"space": space,
		"task": func() (proto.Message, error) {
			return h.CreateTask(t.Context(), h.user, &hubloov1.CreateTaskRequest{SpaceId: h.space, Title: "Again", CommandId: "cmd-task"})
		},
		"criterion": func() (proto.Message, error) {
			return h.AddCriterion(t.Context(), h.user, &hubloov1.AddCriterionRequest{TaskId: it, Text: "Met", CommandId: "cmd-criterion"})
		},
		"comment": func() (proto.Message, error) {
			return h.AddComment(t.Context(), h.user, &hubloov1.AddCommentRequest{TaskId: it, Text: "Hello", CommandId: "cmd-comment"})
		},
		"link": func() (proto.Message, error) {
			return h.AddLink(t.Context(), h.user, &hubloov1.AddLinkRequest{TaskId: it, Url: "https://figma.com/file/1", CommandId: "cmd-link"})
		},
		"file": func() (proto.Message, error) {
			return h.upload(it, "a.txt", "a", "cmd-file"), nil
		},
	} {
		t.Run(name, func(t *testing.T) {
			first, err := call()
			require.NoError(t, err)
			h.changes()

			again, err := call()

			require.NoError(t, err)
			assert.True(t, proto.Equal(first, again), "want %v, got %v", first, again)
			assert.Empty(t, h.changes())
		})
	}
	assert.Len(t, h.files(), 1, "the file sent again is not kept")
	assert.Len(t, h.page(it).GetArtefacts(), 2)
}

func TestATaskAndItsSubtasks(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride")
	h.changes()

	made, err := h.CreateTask(t.Context(), h.user, &hubloov1.CreateTaskRequest{ParentId: top, Title: "Design"})

	require.NoError(t, err)
	assert.Equal(t, h.space, made.GetSpaceId())
	assert.Equal(t, []string{made.GetId()}, h.changes())
	dev := h.create(top, "Dev")
	listed, err := h.ListTasks(t.Context(), h.user, h.space)
	require.NoError(t, err)
	require.Len(t, listed, 3)
	for _, it := range listed {
		if it.GetId() == dev {
			assert.Equal(t, []string{made.GetId()}, it.GetCanWaitForIds())
		}
	}
	require.NoError(t, h.PlaceTask(t.Context(), h.user, &hubloov1.PlaceTaskRequest{TaskId: dev, BeforeTaskId: made.GetId()}))
	listed, err = h.ListTasks(t.Context(), h.user, h.space)
	require.NoError(t, err)
	assert.Equal(t, dev, task.NewTree(listed).Subtasks(top)[0].GetId())
}

func TestTheTasksAboveFollow(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride")
	dev := h.create(top, "Dev")
	model, routes := h.create(dev, "Model"), h.create(dev, "Routes")

	h.set(model, running)
	assert.Equal(t, running, h.status(dev))
	assert.Equal(t, running, h.status(top))
	h.set(routes, blocked)
	assert.Equal(t, blocked, h.status(top))
	h.set(routes, done)
	h.set(model, done)
	assert.Equal(t, review, h.status(dev))
	assert.Equal(t, running, h.status(top), "a sub-task in review leaves the task running")

	h.set(top, done)
	assert.Equal(t, done, h.status(dev), "what was in review under it is done with it")

	added := h.create(dev, "Fix")
	assert.Equal(t, todo, h.status(dev))
	assert.Equal(t, todo, h.status(top))
	require.NoError(t, h.DeleteTask(t.Context(), h.user, added))
	assert.Equal(t, review, h.status(dev))
}

func TestTheTasksAboveAreNoLongerBlockedOnceNoSubtaskIs(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride")
	dev := h.create(top, "Dev")
	model, routes := h.create(dev, "Model"), h.create(dev, "Routes")

	h.set(model, blocked)
	h.set(routes, blocked)
	h.set(model, todo)
	assert.Equal(t, blocked, h.status(top), "a sub-task is blocked still")
	h.set(routes, todo)
	assert.Equal(t, todo, h.status(dev))
	assert.Equal(t, todo, h.status(top))
}

func TestAStatusSetByHandHoldsUntilASubtaskMoves(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride")
	sub := h.create(top, "Dev")
	h.set(sub, running)

	h.set(top, blocked)
	_, err := h.UpdateTask(t.Context(), h.user, &hubloov1.UpdateTaskRequest{TaskId: sub, Title: proto.String("Development")})
	require.NoError(t, err)
	assert.Equal(t, blocked, h.status(top))

	h.set(sub, done)
	assert.Equal(t, review, h.status(top))
}

func TestTheUserMaySayWhatBlocksATask(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride")
	update := func(req *hubloov1.UpdateTaskRequest) *hubloov1.Task {
		req.TaskId = top
		updated, err := h.UpdateTask(t.Context(), h.user, req)
		require.NoError(t, err)
		return updated
	}

	assert.Empty(t, update(&hubloov1.UpdateTaskRequest{Status: blocked.Enum()}).GetBlockedReason(), "nobody has to say")
	assert.Equal(t, "No key yet", update(&hubloov1.UpdateTaskRequest{BlockedReason: proto.String(" No key yet ")}).GetBlockedReason())
	assert.Equal(t, "No key yet", update(&hubloov1.UpdateTaskRequest{Title: proto.String("Share")}).GetBlockedReason())
	assert.Empty(t, update(&hubloov1.UpdateTaskRequest{BlockedReason: proto.String("")}).GetBlockedReason())
	assert.Empty(t, update(&hubloov1.UpdateTaskRequest{Status: todo.Enum(), BlockedReason: proto.String("Late")}).GetBlockedReason())
	_, err := h.UpdateTask(t.Context(), h.user, &hubloov1.UpdateTaskRequest{
		TaskId: top, BlockedReason: proto.String(strings.Repeat("é", taskservice.MaxTitle+1)),
	})
	require.ErrorIs(t, err, taskservice.ErrInvalidArgument)
}

func TestABlockedTaskShowsTheAgentsThatWait(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride")
	dev, design := h.create(top, "Dev"), h.create(top, "Design")
	e := &taskrun.Execution{TaskID: top, State: hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_RUNNING}
	require.NoError(t, h.store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
		if err := tx.Executions().Create(ctx, h.user, e); err != nil {
			return err
		}
		e.SessionID = "ses_o"
		e.Parts = []*taskrun.Part{
			{TaskID: dev, State: taskrun.PartStarted, SessionID: "ses_dev", Blocked: taskrun.CauseAsked},
			{TaskID: design, State: taskrun.PartStarted, SessionID: "ses_design", Blocked: taskrun.CauseFailed},
		}
		return tx.Executions().Save(ctx, h.user, e)
	}))
	h.set(dev, blocked)

	assert.Equal(t, "ses_dev", h.page(dev).GetTask().GetBlockedAgents()[0].GetSessionId())
	listed, err := h.ListTasks(t.Context(), h.user, h.space)
	require.NoError(t, err)
	for _, it := range listed {
		assert.Len(t, it.GetBlockedAgents(), map[string]int{dev: 1}[it.GetId()], "%s is shown as it stands", it.GetTitle())
	}
}

func TestWhatATaskIsAbout(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride")
	sub, other := h.create(top, "Dev"), h.create(top, "Design")
	api := &hubloov1.TaskFolder{Name: "api", Path: "/work/api"}
	app := &hubloov1.TaskFolder{Name: "app", Path: "/work/app"}
	update := func(req *hubloov1.UpdateTaskRequest) (*hubloov1.Task, error) {
		return h.UpdateTask(t.Context(), h.user, req)
	}

	updated, err := update(&hubloov1.UpdateTaskRequest{
		TaskId: top, Description: proto.String(" Live, with a friend.\n"), Folders: &hubloov1.TaskFolders{Folders: []*hubloov1.TaskFolder{api, app, api}},
	})
	require.NoError(t, err)
	assert.Equal(t, "Live, with a friend.", updated.GetDescription())
	assert.Len(t, updated.GetFolders(), 2)

	_, err = update(&hubloov1.UpdateTaskRequest{TaskId: sub, Folders: &hubloov1.TaskFolders{Folders: []*hubloov1.TaskFolder{api, app}}})
	require.ErrorIs(t, err, taskservice.ErrTooManyFolders)
	updated, err = update(&hubloov1.UpdateTaskRequest{
		TaskId: sub, Folders: &hubloov1.TaskFolders{Folders: []*hubloov1.TaskFolder{api}}, Waits: &hubloov1.TaskWaits{TaskIds: []string{other, other}},
	})
	require.NoError(t, err)
	assert.Equal(t, []string{other}, updated.GetWaitsForIds())
	_, err = update(&hubloov1.UpdateTaskRequest{TaskId: other, Waits: &hubloov1.TaskWaits{TaskIds: []string{sub}}})
	require.ErrorIs(t, err, taskservice.ErrCannotWait)
	updated, err = update(&hubloov1.UpdateTaskRequest{TaskId: sub, Folders: &hubloov1.TaskFolders{}, Waits: &hubloov1.TaskWaits{}})
	require.NoError(t, err)
	assert.Empty(t, updated.GetFolders())
	assert.Empty(t, updated.GetWaitsForIds())
}

func TestTheCriteriaAndTheCommentsOfATask(t *testing.T) {
	h := setUp(t)
	it := h.create("", "Task")
	h.changes()
	c, err := h.AddCriterion(t.Context(), h.user, &hubloov1.AddCriterionRequest{TaskId: it, Text: " The link opens "})
	require.NoError(t, err)
	assert.Equal(t, "The link opens", c.GetText())

	c, err = h.UpdateCriterion(t.Context(), h.user, &hubloov1.UpdateCriterionRequest{TaskId: it, CriterionId: c.GetId(), Done: proto.Bool(true)})
	require.NoError(t, err)
	assert.True(t, c.GetDone())
	c, err = h.UpdateCriterion(t.Context(), h.user, &hubloov1.UpdateCriterionRequest{TaskId: it, CriterionId: c.GetId(), Text: proto.String("It opens")})
	require.NoError(t, err)
	assert.True(t, c.GetDone())
	_, err = h.AddComment(t.Context(), h.user, &hubloov1.AddCommentRequest{TaskId: it, Text: "Ready"})
	require.NoError(t, err)

	page := h.page(it)
	require.Len(t, page.GetTask().GetCriteria(), 1)
	assert.Equal(t, "It opens", page.GetTask().GetCriteria()[0].GetText())
	require.Len(t, page.GetComments(), 1)
	assert.Equal(t, []string{it, it, it, it}, h.changes())
	require.NoError(t, h.DeleteCriterion(t.Context(), h.user, it, c.GetId()))
	assert.Empty(t, h.page(it).GetTask().GetCriteria())
	_, err = h.UpdateCriterion(t.Context(), h.user, &hubloov1.UpdateCriterionRequest{TaskId: it, CriterionId: c.GetId()})
	require.ErrorIs(t, err, task.ErrCriterionNotFound)
}

func TestTheArtefactsBelongToTheTaskAtTheTop(t *testing.T) {
	h := setUp(t)
	top := h.create("", "Share a ride")
	sub := h.create(top, "Dev")

	image := h.upload(sub, "folder/Map.PNG", "png", "")
	assert.Equal(t, hubloov1.ArtefactKind_ARTEFACT_KIND_IMAGE, image.GetKind())
	assert.Equal(t, "Map.PNG", image.GetName())
	assert.Equal(t, "image/png", image.GetMediaType())
	assert.Equal(t, top, image.GetTaskId())
	video := h.upload(sub, "Demo.mov", "mov", "")
	assert.Equal(t, hubloov1.ArtefactKind_ARTEFACT_KIND_VIDEO, video.GetKind())
	unknown := h.upload(sub, "report", "text", "")
	assert.Equal(t, hubloov1.ArtefactKind_ARTEFACT_KIND_FILE, unknown.GetKind())
	assert.Equal(t, "application/octet-stream", unknown.GetMediaType())
	link, err := h.AddLink(t.Context(), h.user, &hubloov1.AddLinkRequest{TaskId: sub, Url: " https://figma.com/file/1 "})
	require.NoError(t, err)
	assert.Equal(t, "figma.com", link.GetName())
	assert.Empty(t, link.GetPath())
	same, err := h.AddLink(t.Context(), h.user, &hubloov1.AddLinkRequest{TaskId: sub, Url: "https://figma.com/file/1"})
	require.NoError(t, err)
	assert.Equal(t, link.GetId(), same.GetId(), "the same address is the same link")
	beside, err := h.AddLink(t.Context(), h.user, &hubloov1.AddLinkRequest{TaskId: sub, Url: "https://www.figma.com/file/2/?page=3"})
	require.NoError(t, err)
	assert.Equal(t, "figma.com/file/2/?page=3", beside.GetName(), "another page of the site stands beside it")
	assert.EqualValues(t, 1, beside.GetVersion())

	again := h.upload(top, "Map.PNG", "newer", "")
	assert.EqualValues(t, 2, again.GetVersion())
	content, err := os.ReadFile(again.GetPath())
	require.NoError(t, err)
	assert.Equal(t, "newer", string(content))
	assert.Len(t, h.page(sub).GetArtefacts(), 5)

	require.NoError(t, h.DeleteTask(t.Context(), h.user, sub))
	assert.Len(t, h.files(), 4, "the files stay with the task at the top")
	require.NoError(t, h.DeleteTask(t.Context(), h.user, top))
	assert.Empty(t, h.files())
}

func TestAFileThatDoesNotLandLeavesNothing(t *testing.T) {
	h := setUp(t)
	it := h.create("", "Task")

	_, err := h.AddFile(t.Context(), h.user, taskservice.Upload{TaskID: it, Name: "a.txt"}, iotest.ErrReader(errors.New("cut")))
	require.ErrorContains(t, err, "cut")
	_, err = h.AddFile(t.Context(), h.user, taskservice.Upload{TaskID: "tsk_gone", Name: "a.txt"}, strings.NewReader("a"))
	require.ErrorIs(t, err, task.ErrNotFound)
	_, err = h.db.ExecContext(t.Context(), "CREATE TRIGGER refuse BEFORE INSERT ON task_artefacts BEGIN SELECT RAISE(ABORT, 'refused'); END")
	require.NoError(t, err)
	_, err = h.AddFile(t.Context(), h.user, taskservice.Upload{TaskID: it, Name: "a.txt"}, strings.NewReader("a"))
	require.ErrorContains(t, err, "refused")

	assert.Empty(t, h.files())
}

func TestTheServiceSweepsTheFilesNoArtefactNames(t *testing.T) {
	h := setUp(t)
	kept := h.upload(h.create("", "Task"), "a.txt", "a", "")
	lost := filepath.Join(filepath.Dir(kept.GetPath()), "lost.txt")
	require.NoError(t, os.WriteFile(lost, nil, 0o600))

	h.start()

	assert.FileExists(t, kept.GetPath())
	assert.NoFileExists(t, lost)
	assert.Contains(t, h.logs.String(), "swept")
}

func TestTheServiceStartsWhenTheFilesCannotBeSwept(t *testing.T) {
	h := setUp(t)
	require.NoError(t, os.WriteFile(h.root, nil, 0o600))
	h.start()
	assert.Contains(t, h.logs.String(), "sweep the files")

	require.NoError(t, h.db.Close())
	h.start()
	assert.Contains(t, h.logs.String(), "read the files")
}

func TestARequestTheAppGotWrongIsRefused(t *testing.T) {
	h := setUp(t)
	it := h.create("", "Task")
	c, err := h.AddCriterion(t.Context(), h.user, &hubloov1.AddCriterionRequest{TaskId: it, Text: "Met"})
	require.NoError(t, err)
	long := strings.Repeat("é", taskservice.MaxTitle+1)
	huge := strings.Repeat("é", taskservice.MaxText+1)
	h.changes()

	for name, call := range map[string]func() error{
		"a space without a name": func() error {
			_, err := h.CreateSpace(t.Context(), h.user, &hubloov1.CreateSpaceRequest{Name: " "})
			return err
		},
		"a long name": func() error {
			_, err := h.UpdateSpace(t.Context(), h.user, &hubloov1.UpdateSpaceRequest{SpaceId: h.space, Name: long})
			return err
		},
		"a task without a title": func() error {
			_, err := h.CreateTask(t.Context(), h.user, &hubloov1.CreateTaskRequest{SpaceId: h.space})
			return err
		},
		"an empty title": func() error {
			_, err := h.UpdateTask(t.Context(), h.user, &hubloov1.UpdateTaskRequest{TaskId: it, Title: proto.String("")})
			return err
		},
		"a huge description": func() error {
			_, err := h.UpdateTask(t.Context(), h.user, &hubloov1.UpdateTaskRequest{TaskId: it, Description: &huge})
			return err
		},
		"an unknown status": func() error {
			_, err := h.UpdateTask(t.Context(), h.user, &hubloov1.UpdateTaskRequest{TaskId: it, Status: hubloov1.TaskStatus(42).Enum()})
			return err
		},
		"a relative folder": func() error {
			_, err := h.UpdateTask(t.Context(), h.user, &hubloov1.UpdateTaskRequest{
				TaskId: it, Folders: &hubloov1.TaskFolders{Folders: []*hubloov1.TaskFolder{{Name: "api", Path: "api"}}},
			})
			return err
		},
		"an empty criterion": func() error {
			_, err := h.AddCriterion(t.Context(), h.user, &hubloov1.AddCriterionRequest{TaskId: it})
			return err
		},
		"a criterion emptied": func() error {
			_, err := h.UpdateCriterion(t.Context(), h.user, &hubloov1.UpdateCriterionRequest{TaskId: it, CriterionId: c.GetId(), Text: proto.String("")})
			return err
		},
		"a huge comment": func() error {
			_, err := h.AddComment(t.Context(), h.user, &hubloov1.AddCommentRequest{TaskId: it, Text: huge})
			return err
		},
		"an empty comment": func() error {
			_, err := h.AddComment(t.Context(), h.user, &hubloov1.AddCommentRequest{TaskId: it})
			return err
		},
		"a link that is not one": func() error {
			_, err := h.AddLink(t.Context(), h.user, &hubloov1.AddLinkRequest{TaskId: it, Url: "file:///etc/hosts"})
			return err
		},
		"a link with a long name": func() error {
			_, err := h.AddLink(t.Context(), h.user, &hubloov1.AddLinkRequest{TaskId: it, Url: "https://hubloo.com", Name: long})
			return err
		},
		"a file with a long name": func() error {
			_, err := h.AddFile(t.Context(), h.user, taskservice.Upload{TaskID: it, Name: long}, strings.NewReader("a"))
			return err
		},
	} {
		require.ErrorIs(t, call(), taskservice.ErrInvalidArgument, name)
	}
	assert.Empty(t, h.changes())
}

func TestWhatIsNotThereIsNotFound(t *testing.T) {
	h := setUp(t)
	const gone = "tsk_gone"

	for name, call := range map[string]func() error{
		"get": func() error { _, err := h.GetTask(t.Context(), h.user, gone); return err },
		"create": func() error {
			_, err := h.CreateTask(t.Context(), h.user, &hubloov1.CreateTaskRequest{ParentId: gone, Title: "Lost"})
			return err
		},
		"update": func() error {
			_, err := h.UpdateTask(t.Context(), h.user, &hubloov1.UpdateTaskRequest{TaskId: gone})
			return err
		},
		"place":  func() error { return h.PlaceTask(t.Context(), h.user, &hubloov1.PlaceTaskRequest{TaskId: gone}) },
		"delete": func() error { return h.DeleteTask(t.Context(), h.user, gone) },
		"criterion": func() error {
			_, err := h.AddCriterion(t.Context(), h.user, &hubloov1.AddCriterionRequest{TaskId: gone, Text: "Lost"})
			return err
		},
		"update a criterion": func() error {
			_, err := h.UpdateCriterion(t.Context(), h.user, &hubloov1.UpdateCriterionRequest{TaskId: gone})
			return err
		},
		"comment": func() error {
			_, err := h.AddComment(t.Context(), h.user, &hubloov1.AddCommentRequest{TaskId: gone, Text: "Lost"})
			return err
		},
		"link": func() error {
			_, err := h.AddLink(t.Context(), h.user, &hubloov1.AddLinkRequest{TaskId: gone, Url: "https://hubloo.com"})
			return err
		},
	} {
		require.ErrorIs(t, call(), task.ErrNotFound, name)
	}
	require.ErrorIs(t, h.DeleteCriterion(t.Context(), h.user, gone, "crt_1"), task.ErrCriterionNotFound)
	_, err := h.UpdateSpace(t.Context(), h.user, &hubloov1.UpdateSpaceRequest{SpaceId: "spc_gone", Name: "Lost"})
	require.ErrorIs(t, err, task.ErrSpaceNotFound)
	require.ErrorIs(t, h.PlaceSpace(t.Context(), h.user, &hubloov1.PlaceSpaceRequest{SpaceId: "spc_gone"}), task.ErrSpaceNotFound)
}
