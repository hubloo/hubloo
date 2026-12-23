package taskservice

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/bus"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/task"
)

// agents does what the agents ask through a service of the tasks of its own, without the chats: the
// executors need the tools of the agents, and the chats the executors.
type agents struct {
	tasks   *service
	folders project.FolderInspector
}

// NewAgents returns the Agents that keep the tasks in st, announce their changes on b, hold the files of
// the artefacts in files, and learn from folders what a folder an agent names is.
func NewAgents(
	st store.Store, b bus.Bus, files task.Files, folders project.FolderInspector, log zerolog.Logger,
) Agents {
	return &agents{tasks: &service{store: st, bus: b, files: files, log: log}, folders: folders}
}

func refused(format string, args ...any) error {
	return fmt.Errorf("%w: %s", ErrRefused, fmt.Sprintf(format, args...))
}

// Reason returns the words an error of the Agents has for the agent, false for one that says nothing it
// can act on, such as a failure of the storage.
func Reason(err error) (string, bool) {
	if errors.Is(err, ErrFileTooLarge) {
		return fmt.Sprintf("the file weighs more than %d GB", MaxFile>>30), true
	}
	for _, code := range []error{ErrRefused, ErrInvalidArgument} {
		if errors.Is(err, code) {
			return strings.TrimPrefix(err.Error(), code.Error()+": "), true
		}
	}
	return "", false
}

// reach reads the tree of the task of the session of an agent, and the task taskID the agent names, the
// former when it names none. It refuses a task that is not of that tree.
func (w *work) reach(by Agent, taskID string) (*task.Tree, *hubloov1.Task, error) {
	tree, own, err := w.tree(by.TaskID)
	if errors.Is(err, task.ErrNotFound) {
		return nil, nil, refused("the task of this session is gone: the user deleted it")
	}
	if err != nil || taskID == "" {
		return tree, own, err
	}
	top := tree.Top(own.GetId())
	it := tree.Task(taskID)
	if it == nil || tree.Top(taskID) != top {
		return nil, nil, refused("there is no task %q here: this session reaches %q (%s) and the tasks under it",
			taskID, top.GetTitle(), top.GetId())
	}
	return tree, it, nil
}

// owned refuses to a worker any task but the one of its session.
func owned(by Agent, it *hubloov1.Task) error {
	if by.Role == hubloov1.TaskRole_TASK_ROLE_WORKER && it.GetId() != by.TaskID {
		return refused("%q is not yours to change: you do the task %s alone", it.GetTitle(), by.TaskID)
	}
	return nil
}

// unchanged refuses to change what a task says when it changed since the revision an agent read.
func (w *work) unchanged(it *hubloov1.Task, revision int64) error {
	current, err := w.tasks().Revision(w.ctx, w.userID, it.GetId())
	switch {
	case err != nil:
		return err //nolint:wrapcheck // the error of the repository
	case revision == 0:
		return refused("the revision is missing: read %q, then give the revision you read", it.GetTitle())
	case revision != current:
		return refused("%q changed since you read it, at revision %d: it is at %d now. Read it again, then write from what it says",
			it.GetTitle(), revision, current)
	}
	return nil
}

func (a *agents) Read(ctx context.Context, by Agent, taskID string) (*Reading, error) {
	reading := &Reading{}
	var sess *hubloov1.Session
	err := a.tasks.read(ctx, by.UserID, func(w *work) error {
		tree, it, err := w.reach(by, taskID)
		if err != nil {
			return err
		}
		reading.Tree, reading.Task = tree, it
		if by.Role == hubloov1.TaskRole_TASK_ROLE_CHAT || by.Role == hubloov1.TaskRole_TASK_ROLE_PANEL {
			if sess, err = w.tx.Sessions().Get(w.ctx, w.userID, by.SessionID); err != nil {
				return err //nolint:wrapcheck // the error of the repository
			}
		}
		space, err := w.tasks().Space(w.ctx, w.userID, it.GetSpaceId())
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		reading.Space = space.GetName()
		if reading.Revision, err = w.tasks().Revision(w.ctx, w.userID, it.GetId()); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if reading.Document, err = w.tasks().Document(w.ctx, w.userID, it.GetId()); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		for above := tree.Task(it.GetParentId()); above != nil; above = tree.Task(above.GetParentId()) {
			document, err := w.tasks().Document(w.ctx, w.userID, above.GetId())
			if err != nil {
				return err //nolint:wrapcheck // the error of the repository
			}
			reading.Above = append(reading.Above, Above{Task: above, Document: document})
		}
		slices.Reverse(reading.Above)
		if reading.Artefacts, err = w.tasks().Artefacts(w.ctx, w.userID, tree.Top(it.GetId()).GetId()); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		reading.Comments, err = w.tasks().Comments(w.ctx, w.userID, it.GetId())
		return err //nolint:wrapcheck // the error of the repository
	})
	if err != nil {
		return nil, err
	}
	for _, artefact := range reading.Artefacts {
		a.tasks.locate(artefact)
	}
	if sess != nil {
		reading.OtherFolders = OtherFolders(ctx, reading.Tree, sess)
		if by.Role == hubloov1.TaskRole_TASK_ROLE_CHAT {
			reading.Folder = sess.GetCwd()
		}
	}
	return reading, nil
}

func (a *agents) Update(ctx context.Context, by Agent, change Change) (revision int64, err error) {
	says := change.Title != nil || change.Description != nil || len(change.Criteria) > 0
	if !says && change.Status == nil && change.BlockedReason == nil && change.Folders == nil && change.WaitsFor == nil {
		return 0, refused("nothing was given to change")
	}
	req := &hubloov1.UpdateTaskRequest{
		Title: change.Title, Description: change.Description, Status: change.Status, BlockedReason: change.BlockedReason,
	}
	if change.Folders != nil {
		folders, err := a.place(ctx, by, *change.Folders)
		if err != nil {
			return 0, err
		}
		req.Folders = &hubloov1.TaskFolders{Folders: folders}
	}
	err = a.tasks.run(ctx, by.UserID, func(w *work) error {
		tree, it, err := w.reach(by, change.TaskID)
		if err != nil {
			return err
		}
		if err := owned(by, it); err != nil {
			return err
		}
		if err := w.standing(by, change.Status); err != nil {
			return err
		}
		if says {
			if err := w.unchanged(it, change.Revision); err != nil {
				return err
			}
		}
		if change.WaitsFor != nil {
			waits, err := waitsOf(tree, it, *change.WaitsFor, nil)
			if err != nil {
				return err
			}
			req.Waits = &hubloov1.TaskWaits{TaskIds: waits}
		}
		before := it.GetStatus()
		if err := amend(tree, it, req); errors.Is(err, ErrTooManyFolders) {
			return refused("%q has no sub-tasks: it takes one folder at most", it.GetTitle())
		} else if err != nil {
			return err
		}
		if err := explained(it, change); err != nil {
			return err
		}
		if err := w.write(tree, it, before); err != nil {
			return err
		}
		if err := w.rewrite(it, change.Criteria); err != nil {
			return err
		}
		revision, err = w.tasks().Revision(w.ctx, w.userID, it.GetId())
		return err //nolint:wrapcheck // the error of the repository
	})
	return revision, err
}

// explained refuses to an agent a task it blocks without a reason, or a reason for one that is not blocked.
func explained(it *hubloov1.Task, change Change) error {
	switch isBlocked := it.GetStatus() == hubloov1.TaskStatus_TASK_STATUS_BLOCKED; {
	case !isBlocked && change.BlockedReason != nil:
		return refused("%q is not blocked: a reason goes with the status blocked alone", it.GetTitle())
	case isBlocked && (change.Status != nil || change.BlockedReason != nil) && it.GetBlockedReason() == "":
		return refused("say what blocks %q, in blocked_reason: the page of the task shows it", it.GetTitle())
	}
	return nil
}

// standing refuses the statuses that are not for the agents of an execution to set. A sub-task set
// running by the one that drives it would be taken for one the user does by hand, which nobody ends.
func (w *work) standing(by Agent, status *hubloov1.TaskStatus) error {
	switch {
	case status == nil:
		return nil
	case by.Role == hubloov1.TaskRole_TASK_ROLE_WORKER:
		return refused("you do not set where your task stands: say that it is finished, or that it is blocked, with the tool for it")
	case by.Role != hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR:
		return nil
	case *status == hubloov1.TaskStatus_TASK_STATUS_DONE:
		return refused("you do not set a task done: a sub-task is once its work is merged, and yours once the user says it is good")
	}
	executed, err := w.executed(by.TaskID)
	if err == nil && executed {
		return refused("you do not set where a task stands while the execution runs: start_subtasks, mark_merged and block_task do")
	}
	return err
}

// waitsOf returns the identifiers of the tasks names names, each a key of keys or an identifier, which
// it may wait for.
func waitsOf(tree *task.Tree, it *hubloov1.Task, names []string, keys map[string]string) ([]string, error) {
	allowed := tree.CanWaitFor(it.GetId())
	waits := make([]string, 0, len(names))
	for _, name := range names {
		id := name
		if made, ok := keys[name]; ok {
			id = made
		}
		if tree.Task(id) == nil {
			return nil, refused("%q cannot wait for %q, which names no task", it.GetTitle(), name)
		}
		if !slices.Contains(allowed, id) {
			return nil, refused("%q cannot wait for %q: a task waits for its siblings and for those of the tasks above it, "+
				"never for one that cannot be done before it", it.GetTitle(), name)
		}
		waits = append(waits, id)
	}
	return waits, nil
}

// rewrite adds the criteria of an agent to a task, and gives those it had their new text. A criterion
// that says something else is not met until it is proven again.
func (w *work) rewrite(it *hubloov1.Task, criteria []Criterion) error {
	for _, c := range criteria {
		text, err := checkFilledText("criterion", c.Text)
		if err != nil {
			return err
		}
		if c.ID == "" {
			if _, err := w.tasks().AddCriterion(w.ctx, w.userID, it.GetId(), text); err != nil {
				return err //nolint:wrapcheck // the error of the repository
			}
			continue
		}
		at := slices.IndexFunc(it.GetCriteria(), func(held *hubloov1.TaskCriterion) bool { return held.GetId() == c.ID })
		if at < 0 {
			return refused("%q has no criterion %q", it.GetTitle(), c.ID)
		}
		if it.GetCriteria()[at].GetText() == text {
			continue
		}
		if err := w.tasks().UpdateCriterion(w.ctx, w.userID, it.GetId(), &hubloov1.TaskCriterion{Id: c.ID, Text: text}); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
	}
	return nil
}

func (a *agents) WriteIntention(ctx context.Context, by Agent, change IntentionChange) (revision int64, err error) {
	in, err := checkIntention(change.Intention)
	if err != nil {
		return 0, err
	}
	err = a.tasks.run(ctx, by.UserID, func(w *work) error {
		_, it, err := w.reach(by, change.TaskID)
		if err != nil {
			return err
		}
		if err := owned(by, it); err != nil {
			return err
		}
		if err := w.unchanged(it, change.Revision); err != nil {
			return err
		}
		if err := w.tasks().WriteIntention(w.ctx, w.userID, it.GetId(), in); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if err := w.rewrite(it, change.Criteria); err != nil {
			return err
		}
		if revision, err = w.tasks().Revision(w.ctx, w.userID, it.GetId()); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		return w.changed(it.GetSpaceId(), it.GetId())
	})
	return revision, err
}

// checkIntention returns an intention without the spaces around its texts, refusing one whose document
// or a line is empty or too long. A line is one line.
func checkIntention(in task.Intention) (task.Intention, error) {
	document, err := checkFilledText("document of the intention", in.Document)
	if err != nil {
		return task.Intention{}, err
	}
	checked := task.Intention{Document: document}
	for _, side := range []struct {
		what  string
		given []string
		kept  *[]string
	}{
		{"line of what is wanted", in.Wants, &checked.Wants},
		{"line of what is not wanted", in.NotWants, &checked.NotWants},
	} {
		for _, line := range side.given {
			line, err := checkName(side.what, oneLine(line))
			if err != nil {
				return task.Intention{}, err
			}
			*side.kept = append(*side.kept, line)
		}
	}
	return checked, nil
}

func (a *agents) AddSubtasks(
	ctx context.Context, by Agent, parentID string, subtasks []Subtask,
) (added []*hubloov1.Task, err error) {
	if len(subtasks) == 0 {
		return nil, refused("no sub-task was given")
	}
	paths := make([]string, len(subtasks))
	for i, s := range subtasks {
		paths[i] = s.Folder
	}
	folders, err := a.place(ctx, by, paths)
	if err != nil {
		return nil, err
	}
	err = a.tasks.run(ctx, by.UserID, func(w *work) error {
		_, parent, err := w.reach(by, parentID)
		if err != nil {
			return err
		}
		made := make([]string, len(subtasks))
		keys := make(map[string]string, len(subtasks))
		for i, s := range subtasks {
			if made[i], err = w.addSubtask(parent, s, keys); err != nil {
				return about(s, err)
			}
		}
		tree, _, err := w.tree(parent.GetId())
		if err != nil {
			return err
		}
		for i, s := range subtasks {
			if folders[i] == nil {
				if folders[i], err = onlyFolder(parent); err != nil {
					return about(s, err)
				}
			}
			if err := w.fill(tree, tree.Task(made[i]), s, folders[i], keys); err != nil {
				return about(s, err)
			}
		}
		if err := w.follow(parent.GetId()); err != nil {
			return err
		}
		for _, id := range made {
			added = append(added, tree.Task(id))
		}
		return w.changed(parent.GetSpaceId(), parent.GetId())
	})
	if err != nil {
		return nil, err
	}
	return added, nil
}

// onlyFolder returns the folder of a sub-task of parent that names none: the one parent has, nil when it
// has none. It refuses to choose among several.
func onlyFolder(parent *hubloov1.Task) (*hubloov1.TaskFolder, error) {
	switch held := parent.GetFolders(); len(held) {
	case 0:
		return nil, nil //nolint:nilnil // no folder is no error
	case 1:
		return held[0], nil
	default:
		paths := make([]string, len(held))
		for i, f := range held {
			paths[i] = f.GetPath()
		}
		return nil, refused("%q has several folders: name the one it is done in, among %s", parent.GetTitle(), strings.Join(paths, ", "))
	}
}

// addSubtask creates a sub-task of parent with its title alone, and keeps its key in keys.
func (w *work) addSubtask(parent *hubloov1.Task, s Subtask, keys map[string]string) (string, error) {
	title, err := checkName("title", s.Title)
	if err != nil {
		return "", err
	}
	if _, taken := keys[s.Key]; taken {
		return "", refused("its key %q is the one of another", s.Key)
	}
	made, err := w.tasks().Create(w.ctx, w.userID, task.NewTask{
		SpaceID: parent.GetSpaceId(), ParentID: parent.GetId(), Title: title,
	})
	if err != nil {
		return "", err //nolint:wrapcheck // the error of the repository
	}
	if s.Key != "" {
		keys[s.Key] = made.GetId()
	}
	return made.GetId(), nil
}

// fill gives a sub-task just created, of a tree that holds all those created with it, the rest of what
// it holds; folder is nil for none.
func (w *work) fill(tree *task.Tree, it *hubloov1.Task, s Subtask, folder *hubloov1.TaskFolder, keys map[string]string) error {
	waits, err := waitsOf(tree, it, s.WaitsFor, keys)
	if err != nil {
		return err
	}
	req := &hubloov1.UpdateTaskRequest{Description: &s.Description, Waits: &hubloov1.TaskWaits{TaskIds: waits}}
	if folder != nil {
		req.Folders = &hubloov1.TaskFolders{Folders: []*hubloov1.TaskFolder{folder}}
	}
	if err := amend(tree, it, req); err != nil {
		return err
	}
	if _, err := w.tasks().Update(w.ctx, w.userID, it); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if in := s.Intention; in.Document != "" || len(in.Wants) > 0 || len(in.NotWants) > 0 {
		if in, err = checkIntention(in); err != nil {
			return err
		}
		if err := w.tasks().WriteIntention(w.ctx, w.userID, it.GetId(), in); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
	}
	criteria := make([]Criterion, len(s.Criteria))
	for i, text := range s.Criteria {
		criteria[i].Text = text
	}
	return w.rewrite(it, criteria)
}

// about says which sub-task the refusal err is about; any other error stays as it is.
func about(s Subtask, err error) error {
	if reason, ok := Reason(err); ok {
		return refused("nothing was added, because of the sub-task %q: %s", s.Title, reason)
	}
	return err
}

// place returns the folders of the machine at the absolute paths, nil for an empty one, each as the tasks
// the agent reaches already know it, or as folders finds it. A path in the worksite of the session,
// which goes with it, is the one of the folder of the user it was prepared from. The agents of a task are
// given its folders: one that lies in none of those the tasks hold is refused, and joins them through
// AddFolders or on the page of the task alone.
func (a *agents) place(ctx context.Context, by Agent, paths []string) ([]*hubloov1.TaskFolder, error) {
	var sess *hubloov1.Session
	var known map[string]*hubloov1.TaskFolder
	err := a.tasks.read(ctx, by.UserID, func(w *work) error {
		tree, own, err := w.reach(by, "")
		if err != nil {
			return err
		}
		known = foldersHeld(tree, own)
		sess, err = w.tx.Sessions().Get(w.ctx, w.userID, by.SessionID)
		return err //nolint:wrapcheck // the error of the repository
	})
	if err != nil {
		return nil, err
	}
	var given []string
	folders := make([]*hubloov1.TaskFolder, len(paths))
	for i, path := range paths {
		if path == "" {
			continue
		}
		if !filepath.IsAbs(path) {
			return nil, refused("%q is not an absolute path: name a folder by its whole path", path)
		}
		path = ofUser(sess, path)
		if folders[i] = known[path]; folders[i] != nil {
			continue
		}
		found, err := a.folders.Inspect(ctx, path, false)
		if err != nil {
			return nil, fmt.Errorf("read a folder: %w", err)
		}
		if given == nil {
			given = chosen(ctx, known, sess)
		}
		// What takes too long to follow its links, as a mount that sleeps, comes back as it was named.
		dir, followed := session.ResolveFolderWithin(ctx, found.GetPath(), session.FolderTimeout)
		if !followed || !slices.ContainsFunc(given, func(folder string) bool { return within(folder, dir) }) {
			return nil, refused("%q is no folder the user chose for these tasks, nor a place inside one: %s", path, wayIn(by))
		}
		if !found.GetExists() {
			return nil, refused("there is no folder at %q", path)
		}
		if folders[i] = known[found.GetPath()]; folders[i] == nil {
			folders[i] = folderOf(found)
		}
	}
	return folders, nil
}

// foldersHeld returns the folders of all the tasks of the tree of it, by their path.
func foldersHeld(tree *task.Tree, it *hubloov1.Task) map[string]*hubloov1.TaskFolder {
	folders := map[string]*hubloov1.TaskFolder{}
	top := tree.Top(it.GetId())
	for _, one := range append(tree.Under(top.GetId()), top) {
		for _, f := range one.GetFolders() {
			folders[f.GetPath()] = f
		}
	}
	return folders
}

func folderOf(found *hubloov1.InspectFolderResponse) *hubloov1.TaskFolder {
	return &hubloov1.TaskFolder{
		Name: filepath.Base(found.GetPath()), Path: found.GetPath(), Remote: found.GetRemote(), Place: found.GetPlace(),
	}
}

// wayIn says how a folder the tasks of an agent do not hold joins them.
func wayIn(by Agent) string {
	if by.Role == hubloov1.TaskRole_TASK_ROLE_PANEL {
		return "add it with add_folders first"
	}
	return "ask them to add it on the page of the task, or in the small chat beside it"
}

// chosen returns the folders an agent may name, through their symbolic links: those the tasks it
// reaches hold, and the one the session works for. The small chat works in the home folder when its
// task has none, which nobody chose: its own tells nothing.
func chosen(ctx context.Context, held map[string]*hubloov1.TaskFolder, sess *hubloov1.Session) []string {
	paths := slices.Collect(maps.Keys(held))
	if sess.GetTaskRole() != hubloov1.TaskRole_TASK_ROLE_PANEL {
		paths = append(paths, sess.GetCwd())
	}
	dirs := make([]string, 0, len(paths))
	for _, path := range paths {
		if dir, ok := session.ResolveFolderWithin(ctx, path, session.FolderTimeout); ok && dir != "" {
			dirs = append(dirs, dir)
		}
	}
	return dirs
}

// ofUser returns the path of the user's own folder for a path in the worksite of a session, or for a
// folder that holds the worksite, which is no work of the user, and any other path as it is.
func ofUser(sess *hubloov1.Session, path string) string {
	site, folder := sess.GetWorksite().GetDir(), sess.GetCwd()
	if site == "" {
		return filepath.Clean(path)
	}
	// The worksite holds the whole repository, under its name; the session may work deeper in both.
	for site != filepath.Dir(site) && filepath.Base(site) != sess.GetWorksite().GetName() && filepath.Base(site) == filepath.Base(folder) {
		site, folder = filepath.Dir(site), filepath.Dir(folder)
	}
	if in, err := filepath.Rel(filepath.Clean(path), site); err == nil && in != "." && filepath.IsLocal(in) {
		return sess.GetCwd()
	}
	rel, err := filepath.Rel(site, path)
	if err != nil || !filepath.IsLocal(rel) {
		return filepath.Clean(path)
	}
	return filepath.Join(folder, rel)
}

func (a *agents) AddArtefact(ctx context.Context, by Agent, add Addition) (*hubloov1.Artefact, error) {
	var top string
	if err := a.tasks.read(ctx, by.UserID, func(w *work) error {
		tree, own, err := w.reach(by, "")
		if err != nil {
			return err
		}
		top = tree.Top(own.GetId()).GetId()
		return nil
	}); err != nil {
		return nil, err
	}
	switch {
	case (add.Path == "") == (add.URL == ""):
		return nil, refused("give either the path of a file or a web address")
	case add.URL != "":
		return a.tasks.AddLink(ctx, by.UserID, &hubloov1.AddLinkRequest{TaskId: top, Url: add.URL, Name: add.Name})
	case !filepath.IsAbs(add.Path):
		return nil, refused("%q is not an absolute path: name a file by its whole path", add.Path)
	}
	in, err := a.tasks.files.Open(add.Path)
	if errors.Is(err, task.ErrNoFile) {
		return nil, refused("there is no file to read at %q", add.Path)
	}
	if err != nil {
		return nil, err //nolint:wrapcheck // says what failed
	}
	defer func() { _ = in.Close() }()
	// An agent names a file in words, which may hold a path: only the last part of one would be kept.
	name := strings.ReplaceAll(strings.TrimSpace(add.Name), "/", "-")
	if name == "" {
		name = filepath.Base(add.Path)
	}
	// What the file is follows from its extension, which the name an agent gives often leaves out.
	if ext := filepath.Ext(add.Path); !strings.EqualFold(filepath.Ext(name), ext) {
		name += ext
	}
	return a.tasks.AddFile(ctx, by.UserID, Upload{TaskID: top, Name: name}, in)
}

func (a *agents) ProveCriterion(ctx context.Context, by Agent, criterionID, artefactID string) (proven *hubloov1.Task, err error) {
	err = a.tasks.run(ctx, by.UserID, func(w *work) error {
		tree, own, err := w.reach(by, "")
		if err != nil {
			return err
		}
		top := tree.Top(own.GetId())
		it, criterion := criterionOf(append(tree.Under(top.GetId()), top), criterionID)
		if it == nil {
			return refused("there is no criterion %q in %q nor in the tasks under it", criterionID, top.GetTitle())
		}
		if by.Role == hubloov1.TaskRole_TASK_ROLE_WORKER && !inLine(tree, own, it) {
			return refused("the criterion %q is of %q, which is neither your task nor one above or under it", criterionID, it.GetTitle())
		}
		held, err := w.tasks().Artefacts(w.ctx, w.userID, top.GetId())
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if !slices.ContainsFunc(held, func(a *hubloov1.Artefact) bool { return a.GetId() == artefactID }) {
			return refused("there is no artefact %q in %q: add the proof first, then give its identifier", artefactID, top.GetTitle())
		}
		criterion.Done, criterion.ProofArtefactId = true, artefactID
		if err := w.tasks().UpdateCriterion(w.ctx, w.userID, it.GetId(), criterion); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		proven = it
		return w.changed(it.GetSpaceId(), it.GetId())
	})
	if err != nil {
		return nil, err
	}
	return proven, nil
}

// criterionOf returns a criterion of one of tasks, with that task; nil when none has it.
func criterionOf(tasks []*hubloov1.Task, criterionID string) (*hubloov1.Task, *hubloov1.TaskCriterion) {
	for _, it := range tasks {
		for _, c := range it.GetCriteria() {
			if c.GetId() == criterionID {
				return it, c
			}
		}
	}
	return nil, nil
}

// inLine tells whether two tasks are the same, or one is above the other.
func inLine(tree *task.Tree, one, other *hubloov1.Task) bool {
	return one == other || slices.Contains(tree.Under(one.GetId()), other) || slices.Contains(tree.Under(other.GetId()), one)
}

// pullRequest is the address of the page of a pull request, or of one of its tabs: its host, its
// repository and its number.
var pullRequest = regexp.MustCompile(`^https://([\w.-]+)/([\w.-]+/[\w.-]+)/pull/([1-9]\d*)(?:[/?#].*)?$`)

func (a *agents) RecordPullRequest(ctx context.Context, by Agent, taskID, address, title string) (*hubloov1.TaskPullRequest, error) {
	title, err := checkName("title", title)
	if err != nil {
		return nil, err
	}
	parts := pullRequest.FindStringSubmatch(strings.TrimSpace(address))
	if parts == nil {
		return nil, refused("%q is not the address of a pull request, such as https://github.com/owner/name/pull/12", address)
	}
	number, err := strconv.ParseInt(parts[3], 10, 32)
	if err != nil {
		return nil, refused("%s is the number of no pull request", parts[3])
	}
	recorded := &hubloov1.TaskPullRequest{
		Repository: parts[2], Number: int32(number), Title: title,
		Url: fmt.Sprintf("https://%s/%s/pull/%d", parts[1], parts[2], number),
	}
	err = a.tasks.run(ctx, by.UserID, func(w *work) error {
		_, it, err := w.reach(by, taskID)
		if err != nil {
			return err
		}
		if err := w.tasks().PutPullRequest(w.ctx, w.userID, it.GetId(), recorded); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		return w.changed(it.GetSpaceId(), it.GetId())
	})
	if err != nil {
		return nil, err
	}
	return recorded, nil
}
