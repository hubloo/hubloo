package project_test

import (
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/encoding/prototext"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/project"
	projectsqlite "github.com/hubloo/hubloo/internal/project/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/internal/workspace/fsnotify"
	"github.com/hubloo/hubloo/internal/workspace/gitcli"
	"github.com/hubloo/hubloo/internal/workspace/workspacetest"
)

func TestTheTrackerFollowsARealRepository(t *testing.T) {
	repo := workspacetest.NewRepo(t)
	repo.Commit("README.md", "hello\n", "start")
	repo.Git("remote", "add", "origin", "https://x-access-token:ghp_secret@github.com/Hubloo/Api.git")
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	git := gitcli.New(zerolog.Nop())
	watcher := fsnotify.New(git, zerolog.Nop())
	t.Cleanup(func() { _ = watcher.Close() })
	tracker := project.NewTracker(git, watcher, projectsqlite.New(db), zerolog.Nop())
	t.Cleanup(func() { _ = tracker.Close() })
	updates := make(chan project.Update, 64)
	tracker.Subscribe(func(u project.Update) { updates <- u })

	require.NoError(t, tracker.Track(t.Context(), owner.ID, "ses_1", repo.Dir))
	first := receive(t, updates, func(u project.Update) bool { return u.Project != nil })

	assert.Equal(t, "github.com/hubloo/api", first.Project.GetRemote())
	assert.Equal(t, "Api", first.Project.GetName(), "the name keeps the case of the URL")
	assert.Equal(t, "main", first.Git.GetBranch())
	assert.NotContains(t, prototext.Format(first.Project)+prototext.Format(first.Git), "ghp_secret")

	repo.Commit("login.go", "package login\n", "add the login")
	assert.True(t, tracker.Observe(owner.ID, "ses_1", "git commit -m 'add the login'").Git)
	second := receive(t, updates, func(u project.Update) bool { return u.Git.GetCommitCount() == 2 })

	assert.Equal(t, "add the login", second.Git.GetCommits()[0].GetSubject())
	assert.Equal(t, first.Git.GetProjectId(), second.Git.GetProjectId())
}

// receive returns the first update that satisfies want.
func receive(t *testing.T, updates <-chan project.Update, want func(project.Update) bool) project.Update {
	t.Helper()
	deadline := time.After(20 * time.Second)
	for {
		select {
		case u := <-updates:
			if want(u) {
				return u
			}
		case <-deadline:
			t.Fatal("no such update")
			return project.Update{}
		}
	}
}
