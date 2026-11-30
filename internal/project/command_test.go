package project_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/internal/project"
)

func TestClassify(t *testing.T) {
	t.Parallel()
	git := project.Reaction{Git: true}
	pr := project.Reaction{PullRequest: true}
	both := project.Reaction{Git: true, PullRequest: true}
	cases := map[string]struct {
		command string
		want    project.Reaction
	}{
		"a commit":                        {`git commit -m "fix the login"`, git},
		"a push":                          {"git push -u origin feat", both},
		"a checkout":                      {"git checkout -b feat", git},
		"a worktree":                      {"git worktree add ../api-feat", git},
		"options before the command":      {"git -C ../api -c user.name=x commit -m y", git},
		"a path to git":                   {"/usr/bin/git push", both},
		"a variable set before":           {"GIT_EDITOR=true git rebase --continue", git},
		"a wrapper":                       {"env git stash", git},
		"in a list":                       {"cd api && git add . && git commit -m x", git},
		"after a semicolon":               {"make test; git push", both},
		"a status":                        {"git status --short", project.Reaction{}},
		"a log in a pipe":                 {"git log --oneline | head", project.Reaction{}},
		"options only":                    {"git --version", project.Reaction{}},
		"an option waiting for a value":   {"git -C", project.Reaction{}},
		"no git":                          {"ls -la", project.Reaction{}},
		"empty":                           {"", project.Reaction{}},
		"a pull request created":          {`gh pr create --title "x" --body "y"`, pr},
		"a pull request merged":           {"gh pr merge --squash --delete-branch", both},
		"a pull request checked out":      {"gh pr checkout 12", both},
		"a pull request viewed":           {"gh pr view --json state", project.Reaction{}},
		"another gh command":              {"gh issue create", project.Reaction{}},
		"gh alone":                        {"gh pr", project.Reaction{}},
		"a push inside a substitution":    {"echo $(git push)", both},
		"an assignment that is an option": {"--x=1 git push", project.Reaction{}},
		"a quoted variable for -C":        {`git -C "$WT" push`, both},
		"a substitution for -C":           {`git -C "$(pwd)" push`, both},
		"a git dir from a variable":       {"git --git-dir=$X commit -m y", git},
		"a variable set from a variable":  {"VAR=$X git commit -m y", git},
		"a backtick substitution":         {"echo `git push`", both},
		"a nested substitution":           {`echo "$(cd "$(git rev-parse --show-toplevel)" && git push)"`, both},
		"an unclosed substitution":        {"echo $(git push", both},
		"an unclosed backtick":            {"echo `git push", both},
		"the options of env":              {"env -i -u HOME GIT_DIR=x git commit", git},
		"the options of sudo":             {"sudo -u deploy -E git pull", git},
		"a wrapper alone":                 {"sudo -u", project.Reaction{}},
		"a continued line":                {"git \\\n  push", both},
		"a subshell":                      {"(cd api && gh pr merge 3)", both},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			assert.Equal(t, tc.want, project.Classify(tc.command))
		})
	}
}
