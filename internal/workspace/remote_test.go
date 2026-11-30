package workspace_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/internal/workspace"
)

func TestNormalizeRemoteURL(t *testing.T) {
	t.Parallel()
	cases := map[string]struct{ raw, want string }{
		"github ignores case":       {"https://GitHub.com/Owner/Repo", "github.com/owner/repo"},
		"gitlab ignores case":       {"git@gitlab.com:Group/Sub/Repo.git", "gitlab.com/group/sub/repo"},
		"other hosts keep the case": {"https://Git.Example.com/Team/Repo", "git.example.com/Team/Repo"},
		"empty":                     {"", ""},
		"blank":                     {"   ", ""},
		"scp form":                  {"git@github.com:owner/repo.git", "github.com/owner/repo"},
		"scp form without suffix":   {"git@github.com:owner/repo", "github.com/owner/repo"},
		"scp form without user":     {"github.com:owner/repo.git", "github.com/owner/repo"},
		"scp form with a slash":     {"git@github.com:/owner/repo.git", "github.com/owner/repo"},
		"scp form uppercase host":   {"git@GitHub.COM:Owner/Repo.git", "github.com/owner/repo"},
		"https":                     {"https://github.com/owner/repo.git", "github.com/owner/repo"},
		"https without suffix":      {"https://github.com/owner/repo", "github.com/owner/repo"},
		"https trailing slash":      {"https://github.com/owner/repo/", "github.com/owner/repo"},
		"https suffix and slash":    {"https://github.com/owner/repo.git/", "github.com/owner/repo"},
		"https with credentials":    {"https://user:s3cret@github.com/owner/repo.git", "github.com/owner/repo"},
		"https with a token":        {"https://x-access-token:ghp_abc@github.com/owner/repo", "github.com/owner/repo"},

		"https with port":        {"https://git.example.com:8443/team/repo.git", "git.example.com/team/repo"},
		"http":                   {"http://git.example.com/team/repo.git", "git.example.com/team/repo"},
		"ssh":                    {"ssh://git@github.com/owner/repo.git", "github.com/owner/repo"},
		"ssh with port":          {"ssh://git@github.com:22/owner/repo.git", "github.com/owner/repo"},
		"git protocol":           {"git://github.com/owner/repo.git", "github.com/owner/repo"},
		"nested groups":          {"https://gitlab.com/group/sub/repo.git", "gitlab.com/group/sub/repo"},
		"azure path":             {"https://dev.azure.com/org/project/_git/repo", "dev.azure.com/org/project/_git/repo"},
		"host only":              {"https://example.com", ""},
		"dot segments":           {"https://github.com/owner/../owner/repo.git", "github.com/owner/repo"},
		"surrounding spaces":     {"  git@github.com:owner/repo.git\n", "github.com/owner/repo"},
		"bad escape in password": {"https://user:p%zz@GitHub.com:443/owner/repo.git", "github.com/owner/repo"},
		"git+ssh":                {"git+ssh://git@github.com/owner/repo.git", "github.com/owner/repo"},
		"single label host":      {"git@gitserver:team/repo.git", "gitserver/team/repo"},
		"underscore in the host": {"git@github_work:Owner/Repo.git", "github_work/Owner/Repo"},
		"ipv6 url":               {"ssh://git@[2001:db8::1]:22/team/repo.git", "[2001:db8::1]/team/repo"},
		"ipv6 scp form":          {"git@[2001:db8::1]:team/repo.git", "[2001:db8::1]/team/repo"},
		"ipv6 without user":      {"[::1]:team/repo", "[::1]/team/repo"},

		"bad ipv6":             {"git@[nothost]:team/repo", ""},
		"ipv6 with a zone":     {"git@[fe80::1%en0]:team/repo", ""},
		"bracket without host": {"git@[2001:db8::1:team/repo", ""},
		"ipv4 in brackets":     {"git@[10.0.0.1]:team/repo", ""},
		"bracket after a path": {"./a/[::1]:team/repo", ""},

		"relative path":           {"../remote.git", ""},
		"absolute local path":     {"/srv/git/repo.git", ""},
		"local path with a colon": {"./dir:x/repo", ""},
		"file url":                {"file:///srv/git/repo.git", ""},
		"remote helper":           {"ext::sh -c touch% /tmp/pwned", ""},
		"remote helper with url":  {"fd::17/owner/repo", ""},
		"unknown scheme":          {"foo://github.com/owner/repo", ""},
		"colon first is no host":  {":owner/repo", ""},
		"user only before colon":  {"git@:owner/repo", ""},
		"odd host":                {"git@evil$(x):owner/repo", ""},
		"odd host in a url":       {"https://ev il.com/owner/repo", ""},
		"space in the path":       {"https://github.com/owner/repo name", ""},
		"newline in the path":     {"https://github.com/owner/re%0Apo", ""},
		"no repository":           {"git@github.com:", ""},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			assert.Equal(t, tc.want, workspace.NormalizeRemoteURL(tc.raw))
		})
	}
}

func TestRemoteNameKeepsTheCaseOfTheURL(t *testing.T) {
	t.Parallel()
	cases := map[string]struct{ raw, want string }{
		"scp form":     {"git@github.com:Acme/RepoA.git", "RepoA"},
		"https":        {"https://GitHub.com/Acme/RepoA/", "RepoA"},
		"nested group": {"https://gitlab.com/Group/Sub/MyRepo.git", "MyRepo"},
		"other host":   {"ssh://git@git.example.com:22/Team/Tool", "Tool"},
		"local path":   {"/srv/RepoA.git", ""},
		"empty":        {"", ""},
	}
	for name, tc := range cases {
		assert.Equal(t, tc.want, workspace.RemoteName(tc.raw), name)
	}
}
