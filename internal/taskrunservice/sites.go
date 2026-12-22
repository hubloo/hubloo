package taskrunservice

import (
	"context"
	"errors"
	"fmt"
	"slices"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/taskrun"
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

// Additional returns the folders the driver of an execution works in besides its own: the sites of the
// other projects.
func (f *folders) Additional(ctx context.Context, userID string, sess *hubloov1.Session) (dirs []string, err error) {
	if sess.GetTaskRole() != orchestrator {
		return nil, nil
	}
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
