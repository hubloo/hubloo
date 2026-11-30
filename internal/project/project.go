// Package project knows the projects of the users, the git repositories their sessions work in,
// and follows the git state of each session.
package project

import (
	"context"
	"errors"
	"path"
	"path/filepath"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/workspace"
)

var (
	// ErrNotFound is returned when the project does not exist for the user.
	ErrNotFound = errors.New("PROJECT_NOT_FOUND")
	// ErrIDGiven is returned when a project to ensure already has an identifier: the repository
	// gives it one, so that a caller can never probe the identifiers of other users.
	ErrIDGiven = errors.New("PROJECT_ID_GIVEN")
	// ErrNoIdentity is returned when a project to ensure has neither a remote nor a folder.
	ErrNoIdentity = errors.New("PROJECT_NO_IDENTITY")
)

// ProjectRepository stores the projects. Every call is scoped to a user: a project of another
// user does not exist.
type ProjectRepository interface {
	// Ensure finds the project of the user with the identity of p, its remote or, for a local
	// project, its folder, creating it from p when there is none, and sets p to the project
	// stored: the project of a remote keeps the folder and the name it was created with, so that
	// the sessions of its clones and worktrees never make it change. A new project gets the
	// create time of p, now when it has none, and the update time of p, its create time when it
	// has none. It returns whether the project was created. It refuses a project that has an
	// identifier with ErrIDGiven, one without remote and folder with ErrNoIdentity.
	Ensure(ctx context.Context, userID string, p *hubloov1.Project) (created bool, err error)
	// Get returns a project, or ErrNotFound.
	Get(ctx context.Context, userID, projectID string) (*hubloov1.Project, error)
	// List returns the projects of the user by their update time, the most recent first.
	List(ctx context.Context, userID string) ([]*hubloov1.Project, error)
}

// Of returns the project of a git state, without identifier, and false outside a repository. Its
// folder is the main working tree, so that the linked worktrees of a repository, where agents
// move to work, belong to the same project; a repository without a remote is local, known by
// that folder.
func Of(st workspace.State) (*hubloov1.Project, bool) {
	if !st.IsRepo {
		return nil, false
	}
	folder := st.Root
	if filepath.Base(st.CommonDir) == ".git" {
		folder = filepath.Dir(st.CommonDir)
	}
	p := &hubloov1.Project{Remote: st.Remote, Folder: folder, Name: filepath.Base(folder)}
	if st.Remote != "" {
		// The identity may be lowercased to match the clones of the repository however their
		// URL writes it; the name keeps the case the user knows.
		p.Name = st.RemoteName
		if p.Name == "" {
			p.Name = path.Base(st.Remote)
		}
	}
	return p, true
}
