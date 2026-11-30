package workspace

import (
	"net/netip"
	"net/url"
	"path"
	"regexp"
	"strings"
	"unicode"
)

// caseInsensitiveHosts are the hosts whose owners and repositories ignore case: Owner/Repo and
// owner/repo there are one project.
var caseInsensitiveHosts = map[string]bool{"github.com": true, "gitlab.com": true}

// hostingSchemes are the schemes of the URLs git reaches a hosting server with.
var hostingSchemes = map[string]bool{
	"https": true, "http": true, "ssh": true, "git": true, "git+ssh": true, "ssh+git": true,
}

// remoteHelper is the <transport>::<address> form git hands to a remote helper, such as ext::,
// which runs a command rather than naming a server.
var remoteHelper = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9+.-]*::`)

// hostName is a DNS name, or the single label of a host of the local network or of an ssh alias,
// which may hold underscores.
var hostName = regexp.MustCompile(`^[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?(\.[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?)*$`)

// NormalizeRemoteURL turns the URL of a git remote on a hosting server into the identity of its
// project, the same for its ssh and https forms: host/owner/repo, the host lowercased, without
// user, password, port, scheme or .git suffix, and the whole lowercased on the hosts that ignore
// case. The forms that name a server are a URL of scheme https, http, ssh, git, git+ssh or
// ssh+git, and the [user@]host:path form of ssh; the host is a DNS name, a single label (an ssh
// alias, underscores allowed) or an IPv6 address in brackets, kept in its brackets.
//
// Anything else gives "": a local path, a file:// URL, a remote helper such as ext::, another
// scheme, a host of other characters, a URL without a repository path, or a path that holds a
// space or a control character. The URL is text whoever wrote the configuration of the repository
// chose, so only the forms that name a server and a repository name a project; the others leave
// the repository local, known by its folder.
func NormalizeRemoteURL(raw string) string {
	host, repoPath, ok := parseRemote(raw)
	if !ok {
		return ""
	}
	return join(host, repoPath)
}

// RemoteName returns the name of the repository a remote URL names, in the case the URL writes
// it (RepoA for git@github.com:Acme/RepoA.git): the name shown, where the identity of
// NormalizeRemoteURL may be lowercased. It is "" whenever NormalizeRemoteURL is.
func RemoteName(raw string) string {
	if NormalizeRemoteURL(raw) == "" {
		return ""
	}
	_, repoPath, _ := parseRemote(raw)
	return path.Base(trimRepo(path.Clean("/" + repoPath)))
}

// parseRemote returns the host and the repository path of a remote URL on a hosting server, as
// written, and false for anything else.
func parseRemote(raw string) (host, repoPath string, ok bool) {
	raw = strings.TrimSpace(raw)
	if raw == "" || remoteHelper.MatchString(raw) {
		return "", "", false
	}
	if scheme, _, found := strings.Cut(raw, "://"); found {
		if !hostingSchemes[strings.ToLower(scheme)] {
			return "", "", false
		}
		host, repoPath = splitURL(raw)
	} else if host, repoPath, ok = scpLike(raw); !ok {
		return "", "", false
	}
	if ip, isIP := strings.CutPrefix(host, "["); isIP {
		if ip, ok = strings.CutSuffix(ip, "]"); !ok || !isIPv6(ip) {
			return "", "", false
		}
	} else if !hostName.MatchString(host) {
		return "", "", false
	}
	return host, repoPath, true
}

// isIPv6 tells whether s is an IPv6 address, without a zone.
func isIPv6(s string) bool {
	addr, err := netip.ParseAddr(s)
	return err == nil && addr.Is6() && addr.Zone() == ""
}

// splitURL returns the host and the path of a URL with a scheme.
func splitURL(raw string) (host, repoPath string) {
	u, err := url.Parse(raw)
	if err != nil {
		// The credentials of a URL git accepts but net/url refuses never reach the identity.
		return stripUserinfo(raw)
	}
	host = u.Hostname()
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	return host, u.Path
}

// scpLike splits the [user@]host:path form ssh accepts, which git tells apart from a local path
// by a colon before any slash.
func scpLike(raw string) (host, repoPath string, ok bool) {
	// An IPv6 host is in brackets, its colons inside them.
	if open := strings.Index(raw, "["); open >= 0 && !strings.Contains(raw[:open], "/") &&
		!strings.Contains(raw[:open], ":") {
		end := strings.Index(raw, "]:")
		if end < open {
			return "", "", false
		}
		return raw[open : end+1], raw[end+2:], true
	}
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

// join makes the identity of a repository at repoPath on host, or "" for a path that names no
// repository.
func join(host, repoPath string) string {
	repoPath = trimRepo(path.Clean("/" + repoPath))
	repoPath = strings.TrimPrefix(repoPath, "/")
	if repoPath == "" || strings.ContainsFunc(repoPath, func(r rune) bool {
		return unicode.IsSpace(r) || unicode.IsControl(r)
	}) {
		return ""
	}
	host = strings.ToLower(host)
	if caseInsensitiveHosts[host] {
		repoPath = strings.ToLower(repoPath)
	}
	return host + "/" + repoPath
}

func trimRepo(p string) string {
	p = strings.TrimSuffix(p, "/")
	return strings.TrimSuffix(p, ".git")
}

func stripUserinfo(raw string) (host, repoPath string) {
	_, rest, _ := strings.Cut(raw, "://")
	authority, tail, _ := strings.Cut(rest, "/")
	if at := strings.LastIndex(authority, "@"); at >= 0 {
		authority = authority[at+1:]
	}
	host, _, _ = strings.Cut(authority, ":")
	return host, tail
}
