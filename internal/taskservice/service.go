package taskservice

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"path"
	"slices"
	"strings"
	"unicode/utf8"

	"github.com/rs/zerolog"
	"go.uber.org/fx"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/bus"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/task"
)

type service struct {
	store store.Store
	bus   bus.Bus
	files task.Files
	// chats are nil for the agents, which delete nothing.
	chats Chats
	log   zerolog.Logger
}

// New returns the TaskService kept in st, which announces its changes on b, holds its files in files
// and leaves the chats of the tasks it deletes to chats.
func New(lc fx.Lifecycle, st store.Store, b bus.Bus, files task.Files, chats Chats, log zerolog.Logger) TaskService {
	s := &service{store: st, bus: b, files: files, chats: chats, log: log}
	lc.Append(fx.StartHook(s.sweep))
	return s
}

// sweep deletes the files no artefact names. A failure leaves them for the next start.
func (s *service) sweep(ctx context.Context) {
	var known []string
	err := s.store.Read(ctx, func(ctx context.Context, tx store.Tx) error {
		var err error
		known, err = tx.Tasks().AllFiles(ctx)
		return err //nolint:wrapcheck // the error of the repository
	})
	if err != nil {
		s.log.Warn().Err(err).Msg("read the files of the artefacts")
		return
	}
	removed, err := s.files.Sweep(ctx, known)
	if err != nil {
		s.log.Warn().Err(err).Msg("sweep the files of the artefacts")
	}
	if removed > 0 {
		s.log.Info().Int("removed", removed).Msg("swept the files of the artefacts")
	}
}

// work is a unit of work of a user: the tasks of its transaction and the events it journals.
type work struct {
	ctx    context.Context //nolint:containedctx // the context of the unit of work, which fn is given
	tx     store.Tx
	userID string
	events []*hubloov1.Event
}

// run runs fn in a unit of work of userID, then publishes the events it journaled.
func (s *service) run(ctx context.Context, userID string, fn func(w *work) error) error {
	var events []*hubloov1.Event
	err := s.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		w := &work{ctx: ctx, tx: tx, userID: userID}
		if err := fn(w); err != nil {
			return err
		}
		events = w.events
		return nil
	})
	if err != nil {
		return err //nolint:wrapcheck // the error of fn, or of the store, which says what failed
	}
	for _, e := range events {
		s.bus.Publish(userID, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: e}})
	}
	return nil
}

// read runs fn in a unit of work of userID that only reads.
func (s *service) read(ctx context.Context, userID string, fn func(w *work) error) error {
	return s.store.Read(ctx, func(ctx context.Context, tx store.Tx) error { //nolint:wrapcheck // the error of fn, or of the store
		return fn(&work{ctx: ctx, tx: tx, userID: userID})
	})
}

func (w *work) tasks() task.Repository { return w.tx.Tasks() }

// changed journals that a task of a space changed, or the space itself without a task.
func (w *work) changed(spaceID, taskID string) error {
	e := &hubloov1.Event{Change: &hubloov1.Event_TaskChanged{TaskChanged: &hubloov1.TaskChanged{SpaceId: spaceID, TaskId: taskID}}}
	if _, err := w.tx.Events().Append(w.ctx, w.userID, e); err != nil {
		return err //nolint:wrapcheck // the error of the event log
	}
	w.events = append(w.events, e)
	return nil
}

// tree reads the tasks of the space of a task, with that task.
func (w *work) tree(taskID string) (*task.Tree, *hubloov1.Task, error) {
	it, err := w.tasks().Get(w.ctx, w.userID, taskID)
	if err != nil {
		return nil, nil, err //nolint:wrapcheck // the error of the repository
	}
	listed, err := w.tasks().List(w.ctx, w.userID, it.GetSpaceId())
	if err != nil {
		return nil, nil, err //nolint:wrapcheck // the error of the repository
	}
	tree := task.NewTree(listed)
	return tree, tree.Task(taskID), nil
}

// follow gives a task the status its sub-tasks call for, then the tasks above it in turn, until one
// keeps its own, or is executed.
func (w *work) follow(taskID string) error {
	for taskID != "" {
		if executed, err := w.executed(taskID); err != nil || executed {
			return err
		}
		tree, it, err := w.tree(taskID)
		if err != nil {
			return err
		}
		subtasks := tree.Subtasks(taskID)
		statuses := make([]hubloov1.TaskStatus, len(subtasks))
		for i, sub := range subtasks {
			statuses[i] = sub.GetStatus()
		}
		status := task.Follow(it.GetStatus(), statuses)
		if status == it.GetStatus() {
			return nil
		}
		it.Status = status
		if _, err := w.tasks().Update(w.ctx, w.userID, it); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		taskID = it.GetParentId()
	}
	return nil
}

// repeatedError undoes the unit of work of a command given again, with what it created the first time.
type repeatedError struct{ created string }

func (repeatedError) Error() string { return "REPEATED" }

// create runs fn, which creates something and returns its identifier, in a unit of work of userID
// that records the command. A command given again creates nothing: create returns the identifier of
// the first time, and that it was repeated.
func (s *service) create(
	ctx context.Context, userID, commandID string, fn func(w *work) (string, error),
) (created string, repeated bool, err error) {
	err = s.run(ctx, userID, func(w *work) error {
		made, err := fn(w)
		if err != nil {
			return err
		}
		created = made
		if commandID == "" {
			return nil
		}
		fresh, first, err := w.tx.Commands().Record(w.ctx, userID, commandScope, commandID, made)
		if err == nil && !fresh {
			return repeatedError{created: first}
		}
		return err //nolint:wrapcheck // the error of the command log
	})
	var again repeatedError
	if errors.As(err, &again) {
		return again.created, true, nil
	}
	return created, false, err
}

// commandScope stands for the session in the log of the commands, whose identifiers it never is.
const commandScope = "tasks"

// checkName returns a name or a title without the spaces around it, refusing an empty or long one.
func checkName(what, name string) (string, error) {
	name = strings.TrimSpace(name)
	if name == "" {
		return "", fmt.Errorf("%w: the %s is empty", ErrInvalidArgument, what)
	}
	if utf8.RuneCountInString(name) > MaxTitle {
		return "", fmt.Errorf("%w: the %s is longer than %d characters", ErrInvalidArgument, what, MaxTitle)
	}
	return name, nil
}

// CheckReason returns what blocks a task as one line, refusing an empty or long one.
func CheckReason(reason string) (string, error) { return checkName("reason", oneLine(reason)) }

// oneLine returns a text on one line.
func oneLine(text string) string { return strings.Join(strings.Fields(text), " ") }

// checkText refuses a text that is too long.
func checkText(what, text string) error {
	if utf8.RuneCountInString(text) > MaxText {
		return fmt.Errorf("%w: the %s is longer than %d characters", ErrInvalidArgument, what, MaxText)
	}
	return nil
}

// checkFilledText returns a text without the spaces around it, refusing an empty or long one.
func checkFilledText(what, text string) (string, error) {
	text = strings.TrimSpace(text)
	if text == "" {
		return "", fmt.Errorf("%w: the %s is empty", ErrInvalidArgument, what)
	}
	return text, checkText(what, text)
}

func (s *service) ListSpaces(ctx context.Context, userID string) (spaces []*hubloov1.Space, err error) {
	err = s.read(ctx, userID, func(w *work) error {
		spaces, err = w.tasks().Spaces(w.ctx, userID)
		return err //nolint:wrapcheck // the error of the repository
	})
	return spaces, err
}

func (s *service) CreateSpace(ctx context.Context, userID string, req *hubloov1.CreateSpaceRequest) (space *hubloov1.Space, err error) {
	name, err := checkName("name", req.GetName())
	if err != nil {
		return nil, err
	}
	spaceID, _, err := s.create(ctx, userID, req.GetCommandId(), func(w *work) (string, error) {
		made, err := w.tasks().CreateSpace(w.ctx, userID, name)
		if err != nil {
			return "", err //nolint:wrapcheck // the error of the repository
		}
		return made.GetId(), w.changed(made.GetId(), "")
	})
	if err != nil {
		return nil, err
	}
	err = s.read(ctx, userID, func(w *work) error {
		space, err = w.tasks().Space(w.ctx, userID, spaceID)
		return err //nolint:wrapcheck // the error of the repository
	})
	return space, err
}

func (s *service) UpdateSpace(ctx context.Context, userID string, req *hubloov1.UpdateSpaceRequest) (space *hubloov1.Space, err error) {
	name, err := checkName("name", req.GetName())
	if err != nil {
		return nil, err
	}
	err = s.run(ctx, userID, func(w *work) error {
		if err := w.tasks().RenameSpace(w.ctx, userID, req.GetSpaceId(), name); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if space, err = w.tasks().Space(w.ctx, userID, req.GetSpaceId()); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		return w.changed(req.GetSpaceId(), "")
	})
	return space, err
}

func (s *service) PlaceSpace(ctx context.Context, userID string, req *hubloov1.PlaceSpaceRequest) error {
	return s.run(ctx, userID, func(w *work) error {
		if err := w.tasks().PlaceSpace(w.ctx, userID, req.GetSpaceId(), req.GetBeforeSpaceId()); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		return w.changed(req.GetSpaceId(), "")
	})
}

func (s *service) DeleteSpace(ctx context.Context, userID, spaceID string) error {
	var held, left []string
	err := s.run(ctx, userID, func(w *work) error {
		listed, err := w.tasks().List(w.ctx, userID, spaceID)
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		for _, it := range listed {
			if it.GetParentId() == "" {
				held = append(held, it.GetId())
			}
		}
		if left, err = w.unlink(s.chats, listed...); err != nil {
			return err
		}
		if err := w.tasks().DeleteSpace(w.ctx, userID, spaceID); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		return w.changed(spaceID, "")
	})
	if err != nil {
		return err
	}
	s.chats.StopBehind(userID, left)
	s.removeFiles(held...)
	return nil
}

// unlink makes the chats of tasks about to be deleted ordinary sessions, and returns them.
func (w *work) unlink(chats Chats, tasks ...*hubloov1.Task) ([]string, error) {
	ids := make([]string, len(tasks))
	for i, it := range tasks {
		ids[i] = it.GetId()
	}
	left, events, err := chats.Unlink(w.ctx, w.tx, w.userID, ids)
	w.events = append(w.events, events...)
	return left, err //nolint:wrapcheck // the error of the sessions, which says what failed
}

// removeFiles deletes the files of tasks that are gone. What fails is left for the sweep of the next
// start: the tasks are deleted already.
func (s *service) removeFiles(taskIDs ...string) {
	for _, taskID := range taskIDs {
		if err := s.files.RemoveTask(taskID); err != nil {
			s.log.Warn().Err(err).Msg("remove the files of a task")
		}
	}
}

func (s *service) ListTasks(ctx context.Context, userID, spaceID string) (tasks []*hubloov1.Task, err error) {
	err = s.read(ctx, userID, func(w *work) error {
		if _, err := w.tasks().Space(w.ctx, userID, spaceID); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if tasks, err = w.tasks().List(w.ctx, userID, spaceID); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		tree := task.NewTree(tasks)
		for _, it := range tasks {
			it.CanWaitForIds = tree.CanWaitFor(it.GetId())
		}
		if err := w.showExecutions(tasks...); err != nil {
			return err
		}
		return w.showChats(tasks...)
	})
	return tasks, err
}

func (s *service) GetTask(ctx context.Context, userID, taskID string) (*hubloov1.GetTaskResponse, error) {
	page := &hubloov1.GetTaskResponse{}
	err := s.read(ctx, userID, func(w *work) error {
		tree, it, err := w.tree(taskID)
		if err != nil {
			return err
		}
		if page.Task, err = w.whole(tree, it); err != nil {
			return err
		}
		if page.Comments, err = w.tasks().Comments(w.ctx, userID, taskID); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		page.Artefacts, err = w.tasks().Artefacts(w.ctx, userID, tree.Top(taskID).GetId())
		return err //nolint:wrapcheck // the error of the repository
	})
	if err != nil {
		return nil, err
	}
	for _, a := range page.GetArtefacts() {
		s.locate(a)
	}
	return page, nil
}

func (s *service) GetIntention(ctx context.Context, userID, taskID string) (document string, err error) {
	err = s.read(ctx, userID, func(w *work) error {
		document, err = w.tasks().Document(w.ctx, userID, taskID)
		return err //nolint:wrapcheck // the error of the repository
	})
	return document, err
}

// whole returns a task of a tree with what it may wait for, its chat and its execution.
func (w *work) whole(tree *task.Tree, it *hubloov1.Task) (*hubloov1.Task, error) {
	it = proto.CloneOf(it)
	it.CanWaitForIds = tree.CanWaitFor(it.GetId())
	if err := w.showExecutions(it); err != nil {
		return nil, err
	}
	return it, w.showChats(it)
}

// locate gives an artefact of the repository the path of its file on this machine.
func (s *service) locate(a *hubloov1.Artefact) {
	if a.GetPath() != "" {
		a.Path = s.files.Path(a.GetPath())
	}
}

func (s *service) CreateTask(ctx context.Context, userID string, req *hubloov1.CreateTaskRequest) (created *hubloov1.Task, err error) {
	title, err := checkName("title", req.GetTitle())
	if err != nil {
		return nil, err
	}
	taskID, _, err := s.create(ctx, userID, req.GetCommandId(), func(w *work) (string, error) {
		it := task.NewTask{SpaceID: req.GetSpaceId(), ParentID: req.GetParentId(), Title: title}
		if it.ParentID != "" {
			parent, err := w.tasks().Get(w.ctx, userID, it.ParentID)
			if err != nil {
				return "", err //nolint:wrapcheck // the error of the repository
			}
			it.SpaceID = parent.GetSpaceId()
		}
		made, err := w.tasks().Create(w.ctx, userID, it)
		if err != nil {
			return "", err //nolint:wrapcheck // the error of the repository
		}
		if err := w.follow(it.ParentID); err != nil {
			return "", err
		}
		return made.GetId(), w.changed(made.GetSpaceId(), made.GetId())
	})
	if err != nil {
		return nil, err
	}
	err = s.read(ctx, userID, func(w *work) error {
		tree, it, err := w.tree(taskID)
		if err != nil {
			return err
		}
		created, err = w.whole(tree, it)
		return err
	})
	return created, err
}

func (s *service) UpdateTask(ctx context.Context, userID string, req *hubloov1.UpdateTaskRequest) (updated *hubloov1.Task, err error) {
	err = s.run(ctx, userID, func(w *work) error {
		tree, it, err := w.tree(req.GetTaskId())
		if err != nil {
			return err
		}
		before := it.GetStatus()
		if err := amend(tree, it, req); err != nil {
			return err
		}
		if err := w.write(tree, it, before); err != nil {
			return err
		}
		if tree, it, err = w.tree(it.GetId()); err != nil {
			return err
		}
		updated, err = w.whole(tree, it)
		return err
	})
	return updated, err
}

// write keeps a task of a tree as it was amended, and journals it. When its status is no longer
// before, the tasks in review under one done are done too, and those above it follow.
func (w *work) write(tree *task.Tree, it *hubloov1.Task, before hubloov1.TaskStatus) error {
	if _, err := w.tasks().Update(w.ctx, w.userID, it); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if it.GetStatus() != before {
		if err := w.finish(tree, it); err != nil {
			return err
		}
		if err := w.follow(it.GetParentId()); err != nil {
			return err
		}
	}
	return w.changed(it.GetSpaceId(), it.GetId())
}

// finish makes the tasks in review under a task set done done too: the user looked at the whole.
func (w *work) finish(tree *task.Tree, it *hubloov1.Task) error {
	if it.GetStatus() != hubloov1.TaskStatus_TASK_STATUS_DONE {
		return nil
	}
	for _, under := range tree.Under(it.GetId()) {
		if under.GetStatus() != hubloov1.TaskStatus_TASK_STATUS_REVIEW {
			continue
		}
		under.Status = hubloov1.TaskStatus_TASK_STATUS_DONE
		if _, err := w.tasks().Update(w.ctx, w.userID, under); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
	}
	return nil
}

// amend gives a task of a tree what a request sets, held to the rules.
func amend(tree *task.Tree, it *hubloov1.Task, req *hubloov1.UpdateTaskRequest) (err error) {
	if req.Title != nil {
		if it.Title, err = checkName("title", req.GetTitle()); err != nil {
			return err
		}
	}
	if req.Description != nil {
		if err := checkText("description", req.GetDescription()); err != nil {
			return err
		}
		it.Description = strings.TrimSpace(req.GetDescription())
	}
	if req.Status != nil {
		if _, known := hubloov1.TaskStatus_name[int32(req.GetStatus())]; !known || req.GetStatus() == hubloov1.TaskStatus_TASK_STATUS_UNSPECIFIED {
			return fmt.Errorf("%w: the status is unknown", ErrInvalidArgument)
		}
		it.Status = req.GetStatus()
	}
	if req.BlockedReason != nil {
		// Nobody has to say why.
		if it.BlockedReason = oneLine(req.GetBlockedReason()); it.GetBlockedReason() != "" {
			if it.BlockedReason, err = CheckReason(it.GetBlockedReason()); err != nil {
				return err
			}
		}
	}
	if req.GetFolders() != nil {
		if it.Folders, err = checkFolders(req.GetFolders().GetFolders()); err != nil {
			return err
		}
		if len(it.GetFolders()) > 1 && it.GetParentId() != "" && len(tree.Subtasks(it.GetId())) == 0 {
			return ErrTooManyFolders
		}
	}
	if req.GetWaits() != nil {
		allowed := tree.CanWaitFor(it.GetId())
		var waits []string
		for _, waitsForID := range req.GetWaits().GetTaskIds() {
			if !slices.Contains(allowed, waitsForID) {
				return ErrCannotWait
			}
			if !slices.Contains(waits, waitsForID) {
				waits = append(waits, waitsForID)
			}
		}
		it.WaitsForIds = waits
	}
	return nil
}

// checkFolders returns folders, one per path, refusing one without a name or an absolute path.
func checkFolders(folders []*hubloov1.TaskFolder) ([]*hubloov1.TaskFolder, error) {
	var kept []*hubloov1.TaskFolder
	for _, f := range folders {
		if f.GetName() == "" || !path.IsAbs(f.GetPath()) {
			return nil, fmt.Errorf("%w: a folder needs a name and an absolute path", ErrInvalidArgument)
		}
		if !slices.ContainsFunc(kept, func(k *hubloov1.TaskFolder) bool { return k.GetPath() == f.GetPath() }) {
			kept = append(kept, f)
		}
	}
	return kept, nil
}

func (s *service) PlaceTask(ctx context.Context, userID string, req *hubloov1.PlaceTaskRequest) error {
	return s.run(ctx, userID, func(w *work) error {
		if err := w.tasks().Place(w.ctx, userID, req.GetTaskId(), req.GetBeforeTaskId()); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		return w.changedTask(req.GetTaskId())
	})
}

// changedTask journals that a task changed.
func (w *work) changedTask(taskID string) error {
	it, err := w.tasks().Get(w.ctx, w.userID, taskID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	return w.changed(it.GetSpaceId(), taskID)
}

func (s *service) DeleteTask(ctx context.Context, userID, taskID string) error {
	var (
		top  bool
		left []string
	)
	err := s.run(ctx, userID, func(w *work) error {
		tree, it, err := w.tree(taskID)
		if err != nil {
			return err
		}
		top = it.GetParentId() == ""
		if left, err = w.unlink(s.chats, append(tree.Under(taskID), it)...); err != nil {
			return err
		}
		if err := w.tasks().Delete(w.ctx, userID, taskID); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if err := w.follow(it.GetParentId()); err != nil {
			return err
		}
		return w.changed(it.GetSpaceId(), taskID)
	})
	if err != nil {
		return err
	}
	s.chats.StopBehind(userID, left)
	if top {
		s.removeFiles(taskID)
	}
	return nil
}

func (s *service) AddCriterion(
	ctx context.Context, userID string, req *hubloov1.AddCriterionRequest,
) (added *hubloov1.TaskCriterion, err error) {
	text, err := checkFilledText("criterion", req.GetText())
	if err != nil {
		return nil, err
	}
	criterionID, _, err := s.create(ctx, userID, req.GetCommandId(), func(w *work) (string, error) {
		made, err := w.tasks().AddCriterion(w.ctx, userID, req.GetTaskId(), text)
		if err != nil {
			return "", err //nolint:wrapcheck // the error of the repository
		}
		return made.GetId(), w.changedTask(req.GetTaskId())
	})
	if err != nil {
		return nil, err
	}
	err = s.read(ctx, userID, func(w *work) error {
		added, err = w.criterion(req.GetTaskId(), criterionID)
		return err
	})
	return added, err
}

// criterion returns a criterion of a task.
func (w *work) criterion(taskID, criterionID string) (*hubloov1.TaskCriterion, error) {
	it, err := w.tasks().Get(w.ctx, w.userID, taskID)
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	for _, c := range it.GetCriteria() {
		if c.GetId() == criterionID {
			return c, nil
		}
	}
	return nil, task.ErrCriterionNotFound
}

func (s *service) UpdateCriterion(
	ctx context.Context, userID string, req *hubloov1.UpdateCriterionRequest,
) (updated *hubloov1.TaskCriterion, err error) {
	err = s.run(ctx, userID, func(w *work) error {
		if updated, err = w.criterion(req.GetTaskId(), req.GetCriterionId()); err != nil {
			return err
		}
		if req.Text != nil {
			if updated.Text, err = checkFilledText("criterion", req.GetText()); err != nil {
				return err
			}
		}
		if req.Done != nil {
			if updated.Done = req.GetDone(); !updated.Done {
				updated.ProofArtefactId = ""
			}
		}
		if err := w.tasks().UpdateCriterion(w.ctx, userID, req.GetTaskId(), updated); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		return w.changedTask(req.GetTaskId())
	})
	if err != nil {
		return nil, err
	}
	return updated, nil
}

func (s *service) DeleteCriterion(ctx context.Context, userID, taskID, criterionID string) error {
	return s.run(ctx, userID, func(w *work) error {
		if err := w.tasks().DeleteCriterion(w.ctx, userID, taskID, criterionID); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		return w.changedTask(taskID)
	})
}

func (s *service) AddComment(
	ctx context.Context, userID string, req *hubloov1.AddCommentRequest,
) (added *hubloov1.TaskComment, err error) {
	text, err := checkFilledText("comment", req.GetText())
	if err != nil {
		return nil, err
	}
	commentID, _, err := s.create(ctx, userID, req.GetCommandId(), func(w *work) (string, error) {
		made, err := w.tasks().AddComment(w.ctx, userID, req.GetTaskId(), text)
		if err != nil {
			return "", err //nolint:wrapcheck // the error of the repository
		}
		return made.GetId(), w.changedTask(req.GetTaskId())
	})
	if err != nil {
		return nil, err
	}
	err = s.read(ctx, userID, func(w *work) error {
		comments, err := w.tasks().Comments(w.ctx, userID, req.GetTaskId())
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		at := slices.IndexFunc(comments, func(c *hubloov1.TaskComment) bool { return c.GetId() == commentID })
		if at < 0 {
			return task.ErrNotFound
		}
		added = comments[at]
		return nil
	})
	return added, err
}

func (s *service) AddLink(ctx context.Context, userID string, req *hubloov1.AddLinkRequest) (*hubloov1.Artefact, error) {
	address, err := url.Parse(strings.TrimSpace(req.GetUrl()))
	if err != nil || address.Host == "" || address.Scheme != "http" && address.Scheme != "https" {
		return nil, fmt.Errorf("%w: the address is not a web address", ErrInvalidArgument)
	}
	name, isNamed := req.GetName(), strings.TrimSpace(req.GetName()) != ""
	if !isNamed {
		name = strings.TrimPrefix(address.Host, "www.")
	}
	if name, err = checkName("name", name); err != nil {
		return nil, err
	}
	link := task.NewArtefact{Kind: hubloov1.ArtefactKind_ARTEFACT_KIND_LINK, Name: name, URL: address.String()}
	added, _, err := s.addArtefact(ctx, userID, req.GetTaskId(), req.GetCommandId(), link, func(held []*hubloov1.Artefact) string {
		if isNamed {
			return name
		}
		return siteName(name, address, held)
	})
	return added, err
}

// siteName is the name of a link given without one: that of its site, or, when another page of the same
// site has it already, its address, so that the link stands beside the other and is no version of it.
func siteName(site string, address *url.URL, held []*hubloov1.Artefact) string {
	taken := slices.ContainsFunc(held, func(a *hubloov1.Artefact) bool {
		return a.GetKind() == hubloov1.ArtefactKind_ARTEFACT_KIND_LINK && a.GetName() == site && a.GetUrl() != address.String()
	})
	if !taken {
		return site
	}
	_, whole, _ := strings.Cut(address.String(), "://")
	name := []rune(strings.TrimSuffix(strings.TrimPrefix(whole, "www."), "/"))
	return string(name[:min(len(name), MaxTitle)])
}

// addArtefact adds a to the artefacts of the task at the top of taskID, and tells whether it is kept:
// a command given again answers the artefact it added the first time and keeps nothing of a. named, unless
// it is nil, gives its name from the artefacts the task holds.
func (s *service) addArtefact(
	ctx context.Context, userID, taskID, commandID string, a task.NewArtefact, named func(held []*hubloov1.Artefact) string,
) (added *hubloov1.Artefact, kept bool, err error) {
	artefactID, repeated, err := s.create(ctx, userID, commandID, func(w *work) (string, error) {
		tree, _, err := w.tree(taskID)
		if err != nil {
			return "", err
		}
		a.TaskID = tree.Top(taskID).GetId()
		if named != nil {
			held, err := w.tasks().Artefacts(w.ctx, userID, a.TaskID)
			if err != nil {
				return "", err //nolint:wrapcheck // the error of the repository
			}
			a.Name = named(held)
		}
		made, err := w.tasks().AddArtefact(w.ctx, userID, a)
		if err != nil {
			return "", err //nolint:wrapcheck // the error of the repository
		}
		return made.GetId(), w.changedTask(a.TaskID)
	})
	if err != nil {
		return nil, false, err
	}
	err = s.read(ctx, userID, func(w *work) error {
		held, err := w.tasks().Artefacts(w.ctx, userID, a.TaskID)
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		at := slices.IndexFunc(held, func(one *hubloov1.Artefact) bool { return one.GetId() == artefactID })
		if at < 0 {
			return task.ErrNotFound
		}
		added = held[at]
		return nil
	})
	if err != nil {
		return nil, !repeated, err
	}
	s.locate(added)
	return added, !repeated, nil
}
