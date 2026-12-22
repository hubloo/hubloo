package taskrunservice

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"time"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskservice"
	"github.com/hubloo/hubloo/internal/worksite"
)

// folders gives the sessions of the tasks the folders they work in. It needs no session service, which
// asks it.
type folders struct {
	engine *Engine
	sites  worksite.Sites
}

// NewFolders returns what the sessions ask for the folders of the tasks, prepared by sites.
func NewFolders(engine *Engine, sites worksite.Sites) sessionservice.TaskFolders {
	return &folders{engine: engine, sites: sites}
}

// Place gives the driver of an execution the site of its first project, and prepares those of the
// others; the agent of a sub-task, and a chat the user opened on one, a site branched from the one of
// its project; a reviewer the site its pull request comes from. In a project without a provider, they
// all work in its folder.
func (f *folders) Place(
	ctx context.Context, userID string, sess *hubloov1.Session, req worksite.Request,
) (placed worksite.Placed, ours bool, err error) {
	switch sess.GetTaskRole() {
	case orchestrator:
		return f.gather(ctx, userID, sess, req)
	case worker, chat:
		site, err := f.source(ctx, userID, sess)
		if err != nil || sess.GetTaskRole() == chat && site.Shared() {
			return worksite.Placed{}, false, err
		}
		return f.branch(ctx, site, req)
	case reviewer:
		site, known, err := f.reviewed(ctx, userID, sess)
		if err != nil || !known {
			return worksite.Placed{}, false, err
		}
		if site.Shared() {
			return inFolder(req), true, nil
		}
		placed, err = f.sites.Reopen(ctx, site.Worksite, req)
		return placed, true, wrapped(err)
	case panel, hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED:
	}
	return worksite.Placed{}, false, nil
}

func wrapped(err error) error {
	if err == nil {
		return nil
	}
	return fmt.Errorf("prepare the site of a task: %w", err)
}

// inFolder is the folder asked for itself, its agent told that it is not alone there.
func inFolder(req worksite.Request) worksite.Placed {
	return worksite.Placed{Site: worksite.Site{Dir: req.Folder, Instructions: others}}
}

// branch gives a site branched from that of a project, or the folder when the provider fails.
func (f *folders) branch(ctx context.Context, site taskrun.Site, req worksite.Request) (worksite.Placed, bool, error) {
	if site.Shared() {
		return inFolder(req), true, nil
	}
	placed, err := f.sites.Branch(ctx, site.Worksite, req)
	if err == nil && placed.Declined != nil {
		placed.Site.Instructions = others
	}
	return placed, true, wrapped(err)
}

// source returns the site a session of a sub-task starts from: that of its project in the latest
// execution of the task above it, shared without one, or once its pull request is merged.
func (f *folders) source(ctx context.Context, userID string, sess *hubloov1.Session) (site taskrun.Site, err error) {
	err = f.engine.read(ctx, userID, func(w *work) error {
		tree, sub, err := w.tree(sess.GetTaskId())
		if err != nil || sub.GetParentId() == "" {
			return err
		}
		held, err := w.tx.Executions().OfTask(w.ctx, userID, sub.GetParentId())
		if err != nil || len(held) == 0 {
			return err //nolint:wrapcheck // the error of the repository
		}
		found, _ := held[0].Site(project(tree.Task(sub.GetParentId()), sub, held[0]))
		if !held[0].Merged(found.Worksite.Repository) {
			site = found
		}
		return nil
	})
	return site, err
}

// reviewed returns the site the pull request a session reviews comes from: that of its repository,
// else the first of the execution.
func (f *folders) reviewed(ctx context.Context, userID string, sess *hubloov1.Session) (site taskrun.Site, known bool, err error) {
	err = f.engine.read(ctx, userID, func(w *work) error {
		e, err := w.open(sess.GetTaskId())
		if err != nil || e == nil {
			return err
		}
		for _, s := range e.Sites {
			if session.ResolveFolder(s.Folder) == sess.GetCwd() {
				site, known = s, true
			}
		}
		return nil
	})
	return site, known, err
}

// gather prepares the site of each project of an execution, whose branch is that of the task there: the
// one of the execution before while its pull request is not merged, else a new one. It keeps them, and
// gives the driver the first.
func (f *folders) gather(
	ctx context.Context, userID string, sess *hubloov1.Session, req worksite.Request,
) (first worksite.Placed, ours bool, err error) {
	var (
		projects []*hubloov1.TaskFolder
		earlier  *taskrun.Execution
	)
	err = f.engine.read(ctx, userID, func(w *work) error {
		tree, it, err := w.tree(sess.GetTaskId())
		if err != nil {
			return err
		}
		projects = taskrun.Folders(it, tree.Subtasks(it.GetId()))
		held, err := w.tx.Executions().OfTask(w.ctx, userID, it.GetId())
		if len(held) > 1 {
			earlier = held[1]
		}
		return err //nolint:wrapcheck // the error of the repository
	})
	if err != nil || len(projects) == 0 {
		return worksite.Placed{}, false, err
	}
	sites := make([]taskrun.Site, 0, len(projects))
	for i, p := range projects {
		asked := worksite.Request{Name: req.Name, Folder: session.ResolveFolder(p.GetPath()), Choice: req.Choice}
		if i > 0 {
			asked.Name = fmt.Sprintf("%s-%d", req.Name, i+1)
		}
		placed, err := f.open(ctx, earlier, taskrun.Project(p), asked)
		if err != nil {
			return worksite.Placed{}, true, wrapped(err)
		}
		if i == 0 {
			first = placed
		}
		sites = append(sites, taskrun.Site{Project: taskrun.Project(p), Folder: p.GetPath(), Worksite: placed.Site})
	}
	err = f.engine.change(ctx, userID, func(w *work) error {
		e, err := w.open(sess.GetTaskId())
		if err != nil || e == nil {
			return err
		}
		e.Sites = sites
		return w.save(e)
	})
	return first, true, err
}

// open gives the site of a project of an execution: the one it had in the execution before, while the
// pull request of its branch is not merged, else a new one.
func (f *folders) open(ctx context.Context, earlier *taskrun.Execution, project string, req worksite.Request) (worksite.Placed, error) {
	if earlier != nil {
		if s, known := earlier.Site(project); known && !s.Shared() && !earlier.Merged(s.Worksite.Repository) {
			placed, err := f.sites.Reopen(ctx, s.Worksite, req)
			if err != nil || placed.Declined == nil {
				return placed, err //nolint:wrapcheck // wrapped by the caller
			}
		}
	}
	return f.sites.Open(ctx, req) //nolint:wrapcheck // wrapped by the caller
}

// siteTimeout bounds the preparation of a site, the first clone of its repository included.
const siteTimeout = 30 * time.Minute

// addSite prepares the site of a project the execution of a task has none for, whose branch is that of the
// task there, and tells its driver. It looks for that project itself: the one before may have got its site
// since the work was asked for. The driver is given the folder as its agent starts: one that rests is
// stopped first, so that this message starts it again.
func (s *service) addSite(ctx context.Context, userID, taskID string) error {
	var (
		e *taskrun.Execution
		f *hubloov1.TaskFolder
	)
	if err := s.engine.read(ctx, userID, func(w *work) error {
		sc, err := w.under(taskID)
		if err != nil || sc == nil {
			return err
		}
		if unplaced := sc.exec.Unplaced(sc.tree); len(unplaced) > 0 {
			e, f = sc.exec.Clone(), unplaced[0]
		}
		return nil
	}); err != nil || f == nil {
		return err
	}
	driver, err := s.sessions.Get(ctx, userID, e.SessionID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the sessions
	}
	preparing, cancel := context.WithTimeout(ctx, siteTimeout)
	defer cancel()
	placed, err := s.sites.Open(preparing, worksite.Request{
		Name: fmt.Sprintf("%s-%d", e.SessionID, len(e.Sites)+1), Folder: session.ResolveFolder(f.GetPath()), Choice: driver.GetSettings().Worksite,
	})
	if err != nil {
		return wrapped(err)
	}
	site := taskrun.Site{Project: taskrun.Project(f), Folder: f.GetPath(), Worksite: placed.Site}
	rests := false
	if err := s.engine.read(ctx, userID, func(w *work) error {
		sc, err := w.under(e.TaskID)
		if err == nil && sc != nil {
			rests = sc.view.Agents[e.SessionID].Rests()
		}
		return err
	}); err != nil {
		return err
	}
	if rests {
		if err := s.sessions.Stop(ctx, userID, &hubloov1.StopSessionRequest{SessionId: e.SessionID}); err != nil {
			s.log.Warn().Err(err).Str("session_id", e.SessionID).Msg("stop the agent of an execution to give it another folder")
		}
	}
	kept := false
	err = s.engine.change(ctx, userID, func(w *work) error {
		sc, err := w.under(e.TaskID)
		if err != nil || sc == nil || sc.exec.ID != e.ID {
			return err
		}
		sc.exec.Sites, kept = append(sc.exec.Sites, site), true
		news, err := sc.advance()
		if err != nil {
			return err
		}
		return sc.tell(joined("The execution has one more project, and the work of its sub-tasks is gathered there:\n"+sc.where(site), news))
	})
	if err == nil && !kept && !site.Shared() {
		// The execution ended meanwhile: nobody works there.
		if _, err := s.sites.Release(ctx, site.Worksite, false); err != nil {
			s.log.Info().Str("worksite", site.Worksite.Name).Msg("the site of an execution that ended stays")
		}
	}
	return err
}

// Additional gives the driver of an execution the sites of its other projects to work in, and a chat of the
// user the other folders its task touches, as they are, to read alone.
func (f *folders) Additional(ctx context.Context, userID string, sess *hubloov1.Session) (sessionservice.OtherFolders, error) {
	switch sess.GetTaskRole() {
	case orchestrator:
		dirs, err := f.gathered(ctx, userID, sess)
		return sessionservice.OtherFolders{Works: dirs}, err
	case chat, panel:
		var tree *task.Tree
		if err := f.engine.read(ctx, userID, func(w *work) (err error) {
			tree, _, err = w.tree(sess.GetTaskId())
			return err
		}); err != nil {
			return sessionservice.OtherFolders{}, err
		}
		return sessionservice.OtherFolders{Reads: taskservice.OtherFolders(ctx, tree, sess)}, nil
	case worker, reviewer, hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED:
	}
	return sessionservice.OtherFolders{}, nil
}

// gathered returns the sites of the execution a session drives, but the one it works in.
func (f *folders) gathered(ctx context.Context, userID string, sess *hubloov1.Session) (dirs []string, err error) {
	err = f.engine.read(ctx, userID, func(w *work) error {
		e, err := w.tx.Executions().OfSession(w.ctx, userID, sess.GetId())
		if errors.Is(err, taskrun.ErrNotFound) {
			return nil
		}
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		for _, s := range e.Sites {
			dirs = append(dirs, s.Worksite.Dir)
		}
		return nil
	})
	own := sess.GetWorksite().GetDir()
	if own == "" {
		own = sess.GetCwd()
	}
	return slices.DeleteFunc(dirs, func(dir string) bool { return dir == own }), err
}
