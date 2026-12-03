package project

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/workspace"
)

// ErrRelativeFolder is returned when the folder to inspect is not an absolute path.
var ErrRelativeFolder = errors.New("FOLDER_NOT_ABSOLUTE")

// FolderInspector tells what a folder of the machine is. The app keeps the folders of the user
// across machines and knows a folder of one machine for the same folder of another by where it
// lies in its git repository, which this answers.
type FolderInspector interface {
	// Inspect returns what folder is: its path through its symbolic links, whether it exists and,
	// inside a git repository, its remote, its place in the working tree and whether that tree is a
	// linked worktree. It refuses a relative path with ErrRelativeFolder.
	Inspect(ctx context.Context, folder string) (*hubloov1.InspectFolderResponse, error)
}

type gitFolderInspector struct {
	repo workspace.GitRepository
}

// NewFolderInspector returns a FolderInspector reading the git state of folders through repo.
func NewFolderInspector(repo workspace.GitRepository) FolderInspector {
	return &gitFolderInspector{repo: repo}
}

func (g *gitFolderInspector) Inspect(ctx context.Context, folder string) (*hubloov1.InspectFolderResponse, error) {
	if !filepath.IsAbs(folder) {
		return nil, ErrRelativeFolder
	}
	// A mount that sleeps answers as the folder given, which git then reads or finds missing.
	resolved, _ := session.ResolveFolderWithin(ctx, folder, session.FolderTimeout)
	st, err := g.repo.Locate(ctx, resolved)
	if errors.Is(err, workspace.ErrDirectoryNotFound) {
		return &hubloov1.InspectFolderResponse{Path: resolved}, nil
	}
	if err != nil {
		return nil, fmt.Errorf("read the git state: %w", err)
	}
	answer := &hubloov1.InspectFolderResponse{Path: resolved, Exists: true}
	if !st.IsRepo {
		return answer, nil
	}
	answer.IsRepo = true
	answer.Remote = st.Remote
	answer.Worktree = st.Worktree != ""
	if place, err := filepath.Rel(st.Root, resolved); err == nil && place != "." && filepath.IsLocal(place) {
		answer.Place = filepath.ToSlash(place)
	}
	return answer, nil
}
