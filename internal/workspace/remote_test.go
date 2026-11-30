package workspace_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/internal/workspace"
)

func TestNormalizeRemoteURL(t *testing.T) {
	t.Parallel()
	cases := map[string]struct{ raw, want string }{
		"github ignores case":         {"https://GitHub.com/Owner/Repo", "github.com/owner/repo"},
		"gitlab ignores case":         {"git@gitlab.com:Group/Sub/Repo.git", "gitlab.com/group/sub/repo"},
		"other hosts keep the case":   {"https://Git.Example.com/Team/Repo", "git.example.com/Team/Repo"},
		"relative path from the root": {"../remote.git", "/work/remote"},
		"empty":                       {"", ""},
		"blank":                       {"   ", ""},
		"scp form":                    {"git@github.com:owner/repo.git", "github.com/owner/repo"},
		"scp form without suffix":     {"git@github.com:owner/repo", "github.com/owner/repo"},
		"scp form without user":       {"github.com:owner/repo.git", "github.com/owner/repo"},
		"scp form with a slash":       {"git@github.com:/owner/repo.git", "github.com/owner/repo"},
		"scp form uppercase host":     {"git@GitHub.COM:Owner/Repo.git", "github.com/owner/repo"},
		"https":                       {"https://github.com/owner/repo.git", "github.com/owner/repo"},
		"https without suffix":        {"https://github.com/owner/repo", "github.com/owner/repo"},
		"https trailing slash":        {"https://github.com/owner/repo/", "github.com/owner/repo"},
		"https suffix and slash":      {"https://github.com/owner/repo.git/", "github.com/owner/repo"},
		"https with credentials":      {"https://user:s3cret@github.com/owner/repo.git", "github.com/owner/repo"},
		"https with a token":          {"https://x-access-token:ghp_abc@github.com/owner/repo", "github.com/owner/repo"},

		"https with port":          {"https://git.example.com:8443/team/repo.git", "git.example.com/team/repo"},
		"http":                     {"http://git.example.com/team/repo.git", "git.example.com/team/repo"},
		"ssh":                      {"ssh://git@github.com/owner/repo.git", "github.com/owner/repo"},
		"ssh with port":            {"ssh://git@github.com:22/owner/repo.git", "github.com/owner/repo"},
		"git protocol":             {"git://github.com/owner/repo.git", "github.com/owner/repo"},
		"nested groups":            {"https://gitlab.com/group/sub/repo.git", "gitlab.com/group/sub/repo"},
		"azure path":               {"https://dev.azure.com/org/project/_git/repo", "dev.azure.com/org/project/_git/repo"},
		"host only":                {"https://example.com", "example.com"},
		"dot segments":             {"https://github.com/owner/../owner/repo.git", "github.com/owner/repo"},
		"surrounding spaces":       {"  git@github.com:owner/repo.git\n", "github.com/owner/repo"},
		"bad escape in password":   {"https://user:p%zz@GitHub.com:443/owner/repo.git", "github.com/owner/repo"},
		"absolute local path":      {"/srv/git/repo.git", "/srv/git/repo"},
		"local path trailing":      {"/srv/git/repo/", "/srv/git/repo"},
		"local path with a colon":  {"./dir:x/repo", "/work/repo/dir:x/repo"},
		"file url":                 {"file:///srv/git/repo.git", "/srv/git/repo"},
		"colon first is no host":   {":owner/repo", "/work/repo/:owner/repo"},
		"user only before a colon": {"git@:owner/repo", "/work/repo/git@:owner/repo"},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			assert.Equal(t, tc.want, workspace.NormalizeRemoteURL(tc.raw, "/work/repo"))
		})
	}
}

func TestNormalizeRemoteURLKeepsARelativePathWithoutRoot(t *testing.T) {
	t.Parallel()
	assert.Equal(t, "../remote", workspace.NormalizeRemoteURL("../remote.git", ""))
}
