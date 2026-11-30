package connector

import (
	"fmt"
	"net/url"
	"slices"
	"strings"
)

// RepoRef names a repository by the host of its remote, its owner and its name. The owner may hold
// slashes, for the nested groups of some services.
type RepoRef struct {
	Host  string
	Owner string
	Name  string
}

// String is the normalized remote, host/owner/name: the identity of a project.
func (r RepoRef) String() string {
	return r.Host + "/" + r.Owner + "/" + r.Name
}

// ParseRepo reads a remote: the normalized form (github.com/owner/repo) or a git remote URL
// (https://github.com/owner/repo.git, git@github.com:owner/repo.git, ssh://git@github.com/owner/repo).
// The host is lowercased; the owner and the name keep their case.
func ParseRepo(remote string) (RepoRef, error) {
	rest := strings.TrimSpace(remote)
	switch {
	case strings.Contains(rest, "://"):
		u, err := url.Parse(rest)
		if err != nil {
			return RepoRef{}, fmt.Errorf("%w: %q", ErrInvalidRepo, remote)
		}
		rest = u.Hostname() + u.Path
	case strings.Contains(rest, "@") && strings.Contains(rest, ":"):
		// The scp-like syntax of git: user@host:owner/repo.
		_, rest, _ = strings.Cut(rest, "@")
		rest = strings.Replace(rest, ":", "/", 1)
	}
	rest = strings.TrimSuffix(strings.Trim(rest, "/"), ".git")
	parts := strings.Split(rest, "/")
	if len(parts) < 3 || slices.Contains(parts, "") {
		return RepoRef{}, fmt.Errorf("%w: %q", ErrInvalidRepo, remote)
	}
	return RepoRef{
		Host:  strings.ToLower(parts[0]),
		Owner: strings.Join(parts[1:len(parts)-1], "/"),
		Name:  parts[len(parts)-1],
	}, nil
}
