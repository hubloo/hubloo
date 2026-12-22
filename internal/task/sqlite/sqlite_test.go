package sqlite_test

import (
	"database/sql"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/task/sqlite"
	"github.com/hubloo/hubloo/internal/task/tasktest"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	tasktest.Run(t, func(t *testing.T) tasktest.Repositories {
		db := sqlitetest.Open(t)
		return tasktest.Repositories{Users: usersqlite.New(db), Tasks: sqlite.New(db)}
	})
}

// setUp returns a database, its repository, its default user and a task of theirs.
func setUp(t *testing.T) (*sql.DB, task.Repository, string, *hubloov1.Task) {
	t.Helper()
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	repo := sqlite.New(db)
	space, err := repo.CreateSpace(t.Context(), owner.ID, "Home")
	require.NoError(t, err)
	it, err := repo.Create(t.Context(), owner.ID, task.NewTask{SpaceID: space.GetId(), Title: "Task"})
	require.NoError(t, err)
	return db, repo, owner.ID, it
}

func TestFailuresOfTheDatabaseAreReturned(t *testing.T) {
	db, repo, owner, it := setUp(t)
	require.NoError(t, db.Close())
	ctx := t.Context()

	for name, call := range map[string]func() error{
		"create a space":    func() error { _, err := repo.CreateSpace(ctx, owner, "Work"); return err },
		"spaces":            func() error { _, err := repo.Spaces(ctx, owner); return err },
		"space":             func() error { _, err := repo.Space(ctx, owner, it.GetSpaceId()); return err },
		"rename a space":    func() error { return repo.RenameSpace(ctx, owner, it.GetSpaceId(), "Work") },
		"place a space":     func() error { return repo.PlaceSpace(ctx, owner, it.GetSpaceId(), "") },
		"delete a space":    func() error { return repo.DeleteSpace(ctx, owner, it.GetSpaceId()) },
		"create":            func() error { _, err := repo.Create(ctx, owner, task.NewTask{SpaceID: it.GetSpaceId()}); return err },
		"get":               func() error { _, err := repo.Get(ctx, owner, it.GetId()); return err },
		"list":              func() error { _, err := repo.List(ctx, owner, it.GetSpaceId()); return err },
		"update":            func() error { _, err := repo.Update(ctx, owner, it); return err },
		"place":             func() error { return repo.Place(ctx, owner, it.GetId(), "") },
		"delete":            func() error { return repo.Delete(ctx, owner, it.GetId()) },
		"add a criterion":   func() error { _, err := repo.AddCriterion(ctx, owner, it.GetId(), "Met"); return err },
		"write a criterion": func() error { return repo.UpdateCriterion(ctx, owner, it.GetId(), &hubloov1.TaskCriterion{}) },
		"revision":          func() error { _, err := repo.Revision(ctx, owner, it.GetId()); return err },
		"document":          func() error { _, err := repo.Document(ctx, owner, it.GetId()); return err },
		"write an intention": func() error {
			return repo.WriteIntention(ctx, owner, it.GetId(), task.Intention{Document: "Why"})
		},
		"pull request": func() error {
			return repo.PutPullRequest(ctx, owner, it.GetId(), &hubloov1.TaskPullRequest{Repository: "hubloo/api"})
		},
		"comment":         func() error { _, err := repo.AddComment(ctx, owner, it.GetId(), "Hello"); return err },
		"comments":        func() error { _, err := repo.Comments(ctx, owner, it.GetId()); return err },
		"add an artefact": func() error { _, err := repo.AddArtefact(ctx, owner, task.NewArtefact{TaskID: it.GetId()}); return err },
		"artefacts":       func() error { _, err := repo.Artefacts(ctx, owner, it.GetId()); return err },
		"files":           func() error { _, err := repo.AllFiles(ctx); return err },
	} {
		require.ErrorContains(t, call(), "closed", name)
	}
}

// refuse makes the database refuse every write of a kind on a table.
func refuse(t *testing.T, db *sql.DB, kind, table string) {
	t.Helper()
	_, err := db.ExecContext(t.Context(), "CREATE TRIGGER refuse_"+kind+"_"+table+" BEFORE "+kind+" ON "+table+
		" BEGIN SELECT RAISE(ABORT, 'refused'); END")
	require.NoError(t, err)
}

func TestAWriteTheDatabaseRefusesIsAnError(t *testing.T) {
	db, repo, owner, it := setUp(t)
	ctx := t.Context()
	other, err := repo.Create(ctx, owner, task.NewTask{SpaceID: it.GetSpaceId(), Title: "Other"})
	require.NoError(t, err)

	it.Folders = []*hubloov1.TaskFolder{{Name: "api", Path: "/work/api"}}
	refuse(t, db, "INSERT", "task_folders")
	_, err = repo.Update(ctx, owner, it)
	require.ErrorContains(t, err, "update the folders of a task")
	it.Folders, it.WaitsForIds = nil, []string{other.GetId()}
	refuse(t, db, "INSERT", "task_waits")
	_, err = repo.Update(ctx, owner, it)
	require.ErrorContains(t, err, "update what a task waits for")
	refuse(t, db, "INSERT", "task_criteria")
	_, err = repo.AddCriterion(ctx, owner, it.GetId(), "Met")
	require.ErrorContains(t, err, "add a criterion")
	refuse(t, db, "INSERT", "task_points")
	err = repo.WriteIntention(ctx, owner, it.GetId(), task.Intention{Document: "Why", Wants: []string{"Share"}})
	require.ErrorContains(t, err, "write the lines of an intention")
	document, err := repo.Document(ctx, owner, it.GetId())
	require.NoError(t, err)
	require.Empty(t, document, "an intention is written whole or not at all")
	refuse(t, db, "INSERT", "task_pull_requests")
	err = repo.PutPullRequest(ctx, owner, it.GetId(), &hubloov1.TaskPullRequest{Repository: "hubloo/api", Number: 1})
	require.ErrorContains(t, err, "record a pull request")
	refuse(t, db, "INSERT", "task_comments")
	_, err = repo.AddComment(ctx, owner, it.GetId(), "Hello")
	require.ErrorContains(t, err, "add a comment")
	refuse(t, db, "INSERT", "task_artefact_versions")
	_, err = repo.AddArtefact(ctx, owner, task.NewArtefact{TaskID: it.GetId(), Name: "report"})
	require.ErrorContains(t, err, "add a version of an artefact")
	refuse(t, db, "INSERT", "task_artefacts")
	_, err = repo.AddArtefact(ctx, owner, task.NewArtefact{TaskID: it.GetId(), Name: "report"})
	require.ErrorContains(t, err, "add an artefact")
	refuse(t, db, "INSERT", "tasks")
	_, err = repo.Create(ctx, owner, task.NewTask{SpaceID: it.GetSpaceId(), Title: "Lost"})
	require.ErrorContains(t, err, "create a task")
	refuse(t, db, "UPDATE", "tasks")
	require.ErrorContains(t, repo.Place(ctx, owner, it.GetId(), ""), "order the tasks")
	require.ErrorContains(t, repo.DeleteCriterion(ctx, owner, it.GetId(), "crt_1"), "update a task")
}
