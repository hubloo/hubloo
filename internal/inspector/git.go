package inspector

import (
	"context"

	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/connector"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/project"
)

// gitChanged takes a new git state of a session: it journals it, after its project when found or
// changed, with the pull request of its branch and the states of the modules it changes, and
// watches that pull request.
func (i *inspector) gitChanged(u project.Update) {
	if !i.enter() {
		return
	}
	defer i.callbacks.Done()
	f := i.session(u.SessionID)
	if f == nil {
		return
	}
	ctx := context.Background()
	p := i.projectOf(ctx, f, u)
	i.watch(f, i.targetOf(f, u.Git, p), proto.CloneOf(u.Git), p)
	var events []*hubloov1.Event
	if u.Project != nil {
		events = append(events, &hubloov1.Event{Change: &hubloov1.Event_Project{Project: u.Project}})
	}
	i.refresh(ctx, f, events)
}

// projectOf returns the project of the git state of an update: the one it brings, the one the
// session knows, or the one of the repository. It is nil outside a repository, or when it cannot
// be read: the modules then show the state without the project.
func (i *inspector) projectOf(ctx context.Context, f *followed, u project.Update) *hubloov1.Project {
	id := u.Git.GetProjectId()
	if id == "" {
		return nil
	}
	if u.Project.GetId() == id {
		return proto.CloneOf(u.Project)
	}
	f.mu.Lock()
	known := proto.CloneOf(f.project)
	f.mu.Unlock()
	if known.GetId() == id {
		return known
	}
	got, err := i.projects.Get(ctx, f.userID, id)
	if err != nil {
		f.log.Warn().Err(err).Msg("read the project of the git state")
		return nil
	}
	return got
}

// targetOf returns the branch whose pull request to watch for a session: the current branch of a
// repository whose remote a connector serves, with the credential of the session for it. The
// default branch has no pull request of its own, and is not watched.
func (i *inspector) targetOf(f *followed, git *hubloov1.GitState, p *hubloov1.Project) *watched {
	if p.GetRemote() == "" || git.GetBranch() == "" || git.GetBranch() == git.GetDefaultBranch() {
		return nil
	}
	repo, err := connector.ParseRepo(p.GetRemote())
	if err != nil {
		return nil
	}
	c, err := i.connectors.For(repo)
	if err != nil {
		return nil
	}
	credential := connector.CredentialFrom(f.credentials, c.Auth())
	if credential.IsZero() {
		return nil
	}
	_, pulls := connector.As[connector.PullRequests](c)
	if !pulls {
		return nil
	}
	_, checks := connector.As[connector.Checks](c)
	return &watched{
		target: connector.Target{Repo: repo, Branch: git.GetBranch(), Credential: credential},
		checks: checks,
	}
}

// watched is a target to watch and whether its connector reads the checks.
type watched struct {
	target connector.Target
	checks bool
}
