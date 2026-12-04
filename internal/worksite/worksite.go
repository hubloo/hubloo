// Package worksite gives each session the folder its agent works in: the folder its user chose, or
// a folder a provider of the machine prepares for the session from it, such as an environment of
// Colony (docs/colony.md). The providers live in sub-packages named after their technology
// (folder, colony); the Sites of this package choose, for each session, the provider that serves
// it, and fall back to the folder.
package worksite

import (
	"context"
	"errors"
)

var (
	// ErrNotServed is returned by a provider asked for a folder it does not serve, such as a folder
	// without the file it reads, or while it cannot serve at all: the session works in its folder,
	// and nothing needs to be said.
	ErrNotServed = errors.New("WORKSITE_NOT_SERVED")
	// ErrUnpushedWork is returned by Release for a site whose branch holds commits not pushed: the
	// site is kept.
	ErrUnpushedWork = errors.New("UNPUSHED_WORK")
	// ErrUncommittedWork is returned by Release for a site that holds changes not committed, or
	// whose state cannot be read: the site is kept.
	ErrUncommittedWork = errors.New("UNCOMMITTED_WORK")
	// ErrUnknownProvider is returned for a site of a provider the machine does not have.
	ErrUnknownProvider = errors.New("WORKSITE_UNKNOWN_PROVIDER")
)

// Site is where the agent of a session works.
type Site struct {
	// Provider names the provider that gave it, as its Name says; empty for the folder of the
	// session itself.
	Provider string
	// Name is its name with its provider, such as the name of an environment of Colony; empty for
	// the folder of the session.
	Name string
	// Repository is the repository the site is a worktree of, as its provider names it, such as
	// owner/name; empty for the folder of the session.
	Repository string
	// Dir is the folder the agent works in.
	Dir string
	// Branch is the branch it works on, as it was when the site was last given or let go; empty
	// when the provider made none.
	Branch string
	// Instructions are what the agent is told of the site, after its own instructions; empty for
	// none. They are given each time the site is, never stored.
	Instructions string
	// Renewed tells that the site the session had and its branch were both gone, so the site was
	// made anew from the default branch of its repository. It is told once, never stored.
	Renewed bool
	// FromSource tells that a site branched for a copy starts from the last commit of the site of
	// its source, the commits the source did not push included. It is told once, never stored.
	FromSource bool
}

// Request asks for the site of a new session.
type Request struct {
	// Name is the name the site takes with its provider, unique on the machine.
	Name string
	// Folder is the folder the user chose for the session, its links resolved: a provider prepares
	// the site from it, and the session keeps it.
	Folder string
}

// Status tells whether a provider gives sites now.
type Status struct {
	// Provider is the provider it is about.
	Provider string
	// Available tells whether it gives sites now.
	Available bool
	// Version is the version of what serves the sites, such as the version of Colony; empty when
	// unknown.
	Version string
	// Path is the executable of what serves the sites; empty when none was found.
	Path string
	// Code is the stable code of why it is not available, such as COLONY_NOT_FOUND; empty when it
	// is.
	Code string
	// Reason says, in a sentence, why it is not available; empty when it is.
	Reason string
}

// Provider gives sessions the sites of one technology.
type Provider interface {
	// Name names the provider on the sites it gives, such as colony; empty for the provider of the
	// folder of the session itself.
	Name() string
	// Status tells whether the provider gives sites now, and why not. It looks again for what
	// serves the sites when that may have appeared or changed since the last time.
	Status(ctx context.Context) Status
	// Open gives a new session a site for the folder its user chose; it may take minutes, as for a
	// first clone. ErrNotServed when the provider does not serve that folder, or cannot serve now.
	Open(ctx context.Context, req Request) (Site, error)
	// Reopen gives a session the site it had again, as its agent starts once more: the same while
	// it is there, else made again on its branch, else made anew from the default branch of the
	// repository. ErrNotServed when the provider cannot serve now.
	Reopen(ctx context.Context, site Site, req Request) (Site, error)
	// Branch gives a new session, a duplicate or a fork of the session of source, a site of its own
	// on a new branch from the branch of source, as far as the provider can reach it: what source
	// did not commit stays there. ErrNotServed when the provider cannot serve now.
	Branch(ctx context.Context, source Site, req Request) (Site, error)
	// Release lets the site of a session go, once the session is archived or deleted, and returns
	// it as it was then, its branch the last it worked on. ErrUnpushedWork or ErrUncommittedWork
	// when it holds work that is not pushed or not committed: the site is kept, unless discard. A
	// site already gone is no error.
	Release(ctx context.Context, site Site, discard bool) (Site, error)
}

// Placed is the site given to a session, and why a provider that could have served it did not.
type Placed struct {
	// Site is the site given.
	Site Site
	// Declined is why the provider that should have served the session failed to, the session
	// working in its folder instead; nil when none did.
	Declined error
}

// Sites gives each session of the machine its site, through the providers of the machine: what a
// session service asks.
type Sites interface {
	// Open gives a new session the site of the first provider that serves its folder, else the
	// folder itself.
	Open(ctx context.Context, req Request) (Placed, error)
	// Reopen gives a session the site it had again, through the provider that gave it; when that
	// provider fails, the session works in its folder.
	Reopen(ctx context.Context, site Site, req Request) (Placed, error)
	// Branch gives a duplicate or a fork a site of its own from the site of its source, through
	// the provider of the source; when that provider fails, the session works in its folder.
	Branch(ctx context.Context, source Site, req Request) (Placed, error)
	// Release lets the site of a session go through the provider that gave it, as Provider.Release.
	Release(ctx context.Context, site Site, discard bool) (Site, error)
	// Statuses tells whether each provider but the folder gives sites now, and why not.
	Statuses(ctx context.Context) []Status
}
