package workspace

import (
	"net/url"
	"path"
	"strings"
)

// caseInsensitiveHosts are the hosts whose owners and repositories ignore case: Owner/Repo and
// owner/repo there are one project.
var caseInsensitiveHosts = map[string]bool{"github.com": true, "gitlab.com": true}

// NormalizeRemoteURL turns the URL of a git remote into the identity of its project, the same
// for its ssh and https forms: host/owner/repo, the host lowercased, without user, password,
// port, scheme or .git suffix, and the whole lowercased on the hosts that ignore case. A local
// path stays a path, cleaned the same way, a relative one resolved against root, the top of the
// working tree git resolves it from. An empty URL stays empty.
func NormalizeRemoteURL(raw, root string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if strings.Contains(raw, "://") {
		return normalizeURL(raw)
	}
	if host, repoPath, ok := scpLike(raw); ok {
		return join(host, repoPath)
	}
	if !path.IsAbs(raw) && root != "" {
		raw = path.Join(root, raw)
	}
	return trimRepo(path.Clean(raw))
}

// normalizeURL handles the scheme forms: ssh://, https://, git://, file://.
func normalizeURL(raw string) string {
	u, err := url.Parse(raw)
	if err != nil {
		// The credentials of a URL git accepts but net/url refuses never reach the identity.
		return stripUserinfo(raw)
	}
	if u.Scheme == "file" {
		return trimRepo(path.Clean(u.Path))
	}
	return join(u.Hostname(), u.Path)
}

// scpLike splits the [user@]host:path form ssh accepts, which git tells apart from a local path
// by a colon before any slash.
func scpLike(raw string) (host, repoPath string, ok bool) {
	colon := strings.Index(raw, ":")
	if colon <= 0 {
		return "", "", false
	}
	if slash := strings.Index(raw, "/"); slash >= 0 && slash < colon {
		return "", "", false
	}
	host = raw[:colon]
	if at := strings.LastIndex(host, "@"); at >= 0 {
		host = host[at+1:]
	}
	return host, raw[colon+1:], host != ""
}

func join(host, repoPath string) string {
	repoPath = trimRepo(path.Clean("/" + repoPath))
	repoPath = strings.TrimPrefix(repoPath, "/")
	host = strings.ToLower(host)
	if caseInsensitiveHosts[host] {
		repoPath = strings.ToLower(repoPath)
	}
	if repoPath == "" {
		return host
	}
	return host + "/" + repoPath
}

func trimRepo(p string) string {
	p = strings.TrimSuffix(p, "/")
	return strings.TrimSuffix(p, ".git")
}

func stripUserinfo(raw string) string {
	_, rest, _ := strings.Cut(raw, "://")
	authority, tail, _ := strings.Cut(rest, "/")
	if at := strings.LastIndex(authority, "@"); at >= 0 {
		authority = authority[at+1:]
	}
	host, _, _ := strings.Cut(authority, ":")
	return join(host, tail)
}
