package taskservice

import (
	"context"
	"errors"
	"path/filepath"
	"slices"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

func (a *agents) AddFolders(ctx context.Context, by Agent, taskID string, paths []string) (*FoldersAdded, error) {
	if len(paths) == 0 {
		return nil, refused("no folder was given")
	}
	var known map[string]*hubloov1.TaskFolder
	if err := a.tasks.read(ctx, by.UserID, func(w *work) error {
		tree, it, err := w.reach(by, taskID)
		if err != nil {
			return err
		}
		known = foldersHeld(tree, it)
		return nil
	}); err != nil {
		return nil, err
	}
	out := &FoldersAdded{}
	var found []*hubloov1.TaskFolder
	for _, path := range paths {
		folder, err := a.clone(ctx, known, path)
		if reason, ok := Reason(err); ok {
			out.LeftOut = append(out.LeftOut, reason)
			continue
		}
		if err != nil {
			return nil, err
		}
		if !holds(found, folder) {
			found = append(found, folder)
		}
	}
	err := a.tasks.run(ctx, by.UserID, func(w *work) error {
		tree, it, err := w.reach(by, taskID)
		if err != nil {
			return err
		}
		out.Task = it
		for _, folder := range found {
			if holds(it.GetFolders(), folder) {
				out.Held = append(out.Held, folder)
			} else {
				out.Added = append(out.Added, folder)
			}
		}
		if len(out.Added) == 0 {
			return nil
		}
		req := &hubloov1.UpdateTaskRequest{Folders: &hubloov1.TaskFolders{Folders: slices.Concat(it.GetFolders(), out.Added)}}
		if err := amend(tree, it, req); errors.Is(err, ErrTooManyFolders) {
			above := tree.Task(it.GetParentId())
			return refused("%q has no sub-tasks: it takes one folder at most. Add them to the task above it, %q (%s)",
				it.GetTitle(), above.GetTitle(), above.GetId())
		} else if err != nil {
			return err
		}
		return w.write(tree, it, it.GetStatus())
	})
	if err != nil {
		return nil, err
	}
	return out, nil
}

// clone returns the folder of the machine at path, as one of known when they hold it. Any other is
// refused unless it lies in a git repository, and in the clone itself: a linked worktree goes with the
// work it was made for. So is one a symbolic link leads to, which a repository may hold: the user, asked
// about path, would let in a folder they were not shown.
func (a *agents) clone(ctx context.Context, known map[string]*hubloov1.TaskFolder, path string) (*hubloov1.TaskFolder, error) {
	if !filepath.IsAbs(path) {
		return nil, refused("%q is not an absolute path: name a folder by its whole path", path)
	}
	path = filepath.Clean(path)
	if folder := known[path]; folder != nil {
		return folder, nil
	}
	found, err := a.folders.Inspect(ctx, path, false)
	switch {
	case ctx.Err() != nil:
		return nil, ctx.Err() //nolint:wrapcheck // the agent no longer waits
	case err != nil:
		// A folder git fails on, or a mount that sleeps, is no reason to lose the others.
		a.tasks.log.Warn().Err(err).Msg("read a folder an agent adds")
		return nil, refused("%q could not be read", path)
	case known[found.GetPath()] != nil:
		return known[found.GetPath()], nil
	case !found.GetExists():
		return nil, refused("there is no folder at %q", path)
	case !found.GetIsRepo():
		return nil, refused("%q is in no git repository", path)
	case found.GetWorktree():
		return nil, refused("%q is in a linked worktree: name the clone it was made from", path)
	case found.GetPath() != path:
		return nil, refused("%q leads to %q: name that folder itself", path, found.GetPath())
	}
	return folderOf(found), nil
}

// holds tells whether folders has the one at the path of folder.
func holds(folders []*hubloov1.TaskFolder, folder *hubloov1.TaskFolder) bool {
	return slices.ContainsFunc(folders, func(f *hubloov1.TaskFolder) bool { return f.GetPath() == folder.GetPath() })
}
