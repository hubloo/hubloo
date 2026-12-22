package taskservice

import (
	"context"
	"path/filepath"
	"slices"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/task"
)

// OtherFolders returns the folders of the user a chat of a task of tree is given besides the one it works
// for, to read alone: those of its task, then of the tasks under it, each once, through their symbolic
// links. What lies in the folder it works for, which its agent has already, is left out, and so is a folder
// no longer there. So is one that holds the folder its agent works in: refusing its edits there would refuse
// those of its own work.
func OtherFolders(ctx context.Context, tree *task.Tree, chat *hubloov1.Session) []string {
	it := tree.Task(chat.GetTaskId())
	if it == nil {
		return nil
	}
	works := chat.GetWorksite().GetDir()
	if works == "" {
		works = chat.GetCwd()
	}
	var dirs []string
	seen := map[string]bool{}
	for _, of := range append([]*hubloov1.Task{it}, tree.Under(it.GetId())...) {
		for _, f := range of.GetFolders() {
			if seen[f.GetPath()] {
				continue
			}
			seen[f.GetPath()] = true
			dir, there := session.FindFolder(ctx, f.GetPath())
			if there && !within(chat.GetCwd(), dir) && !within(dir, works) && !slices.Contains(dirs, dir) {
				dirs = append(dirs, dir)
			}
		}
	}
	return dirs
}

// within tells whether path is folder, or lies in it.
func within(folder, path string) bool {
	rel, err := filepath.Rel(folder, path)
	return err == nil && filepath.IsLocal(rel)
}
