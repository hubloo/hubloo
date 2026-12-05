package project

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/internal/workspace"
)

// ErrRelativeFolder is returned when the folder to inspect is not an absolute path.
var ErrRelativeFolder = errors.New("FOLDER_NOT_ABSOLUTE")

// FolderInspector tells what a folder of the machine is. The app keeps the folders of the user
// across machines and knows a folder of one machine for the same folder of another by where it
// lies in its git repository, which this answers.
type FolderInspector interface {
	// Inspect returns what folder is: its path through its symbolic links, whether it exists and,
	// inside a git repository, its remote, its current branch, its place in the working tree and
	// whether that tree is a linked worktree. With worksites, it tells too the worksites the
	// providers of the machine would prepare for a session in the folder, which may take seconds.
	// It refuses a relative path with ErrRelativeFolder.
	Inspect(ctx context.Context, folder string, worksites bool) (*hubloov1.InspectFolderResponse, error)
}

type gitFolderInspector struct {
	repo  workspace.GitRepository
	sites worksite.Sites
}

// NewFolderInspector returns a FolderInspector reading the git state of folders through repo, and
// asking sites what a session in them may work in.
func NewFolderInspector(repo workspace.GitRepository, sites worksite.Sites) FolderInspector {
	return &gitFolderInspector{repo: repo, sites: sites}
}

func (g *gitFolderInspector) Inspect(
	ctx context.Context, folder string, worksites bool,
) (*hubloov1.InspectFolderResponse, error) {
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
	if worksites {
		answer.Worksites = offers(g.sites.Offers(ctx, resolved))
	}
	if !st.IsRepo {
		return answer, nil
	}
	answer.IsRepo = true
	answer.Remote = st.Remote
	answer.Branch = st.Branch
	answer.Worktree = st.Worktree != ""
	if place, err := filepath.Rel(st.Root, resolved); err == nil && place != "." && filepath.IsLocal(place) {
		answer.Place = filepath.ToSlash(place)
	}
	return answer, nil
}

func offers(of []worksite.Offer) []*hubloov1.WorksiteOffer {
	out := make([]*hubloov1.WorksiteOffer, 0, len(of))
	for _, o := range of {
		out = append(out, &hubloov1.WorksiteOffer{Provider: o.Provider, Title: o.Title, Base: o.Base})
	}
	return out
}
