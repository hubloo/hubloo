package sqlite_test

import (
	"context"
	"database/sql"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
	tasksqlite "github.com/hubloo/hubloo/internal/task/sqlite"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskrun/sqlite"
	"github.com/hubloo/hubloo/internal/taskrun/taskruntest"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	taskruntest.Run(t, func(t *testing.T) taskruntest.Repositories {
		db := sqlitetest.Open(t)
		return taskruntest.Repositories{Users: usersqlite.New(db), Tasks: tasksqlite.New(db), Executions: sqlite.New(db)}
	})
}

// setUp returns a database, its repository, its default user and an execution of a task of theirs
// that holds one of everything.
func setUp(t *testing.T) (*sql.DB, taskrun.Repository, string, *taskrun.Execution) {
	t.Helper()
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	tasks := tasksqlite.New(db)
	space, err := tasks.CreateSpace(t.Context(), owner.ID, "Home")
	require.NoError(t, err)
	it, err := tasks.Create(t.Context(), owner.ID, task.NewTask{SpaceID: space.GetId(), Title: "Task"})
	require.NoError(t, err)
	sub, err := tasks.Create(t.Context(), owner.ID, task.NewTask{SpaceID: space.GetId(), ParentID: it.GetId(), Title: "Sub-task"})
	require.NoError(t, err)
	repo := sqlite.New(db)
	e := &taskrun.Execution{
		TaskID: it.GetId(), State: hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_RUNNING,
		Sites: []taskrun.Site{{Project: "/work/a"}}, Parts: []*taskrun.Part{{TaskID: sub.GetId(), State: taskrun.PartWaiting}},
		Reviews: []*taskrun.Review{{URL: "https://github.com/acme/api/pull/1"}},
	}
	require.NoError(t, repo.Create(t.Context(), owner.ID, e))
	return db, repo, owner.ID, e
}

func TestFailuresOfTheDatabaseAreReturned(t *testing.T) {
	db, repo, owner, e := setUp(t)
	require.NoError(t, db.Close())
	ctx := t.Context()

	for name, call := range map[string]func() error{
		"create":            func() error { return repo.Create(ctx, owner, &taskrun.Execution{TaskID: e.TaskID}) },
		"of a task":         func() error { _, err := repo.OfTask(ctx, owner, e.TaskID); return err },
		"of a session":      func() error { _, err := repo.OfSession(ctx, owner, "ses_o"); return err },
		"open":              func() error { _, err := repo.Open(ctx, owner); return err },
		"unarchived":        func() error { _, err := repo.Unarchived(ctx, owner); return err },
		"latest":            func() error { _, err := repo.Latest(ctx, owner, "spc_1"); return err },
		"save":              func() error { return repo.Save(ctx, owner, e) },
		"delete":            func() error { return repo.Delete(ctx, owner, e.ID) },
		"add a message":     func() error { return repo.AddMessage(ctx, owner, &taskrun.Message{TaskID: e.TaskID}) },
		"deliver a message": func() error { return repo.SaveMessage(ctx, owner, taskrun.Message{ID: "msg_1"}) },
		"drop a message":    func() error { return repo.DropMessage(ctx, owner, "msg_1") },
		"messages":          func() error { _, err := repo.Messages(ctx, owner, e.TaskID); return err },
		"undelivered":       func() error { _, err := repo.Undelivered(ctx, owner); return err },
	} {
		require.ErrorContains(t, call(), "closed", name)
	}
}

func TestAWriteTheDatabaseRefusesIsAnErrorAndChangesNothing(t *testing.T) {
	for table, want := range map[string]string{
		"task_execution_sites":    "save the sites of an execution",
		"task_execution_subtasks": "save the sub-tasks of an execution",
		"task_execution_reviews":  "save the reviews of an execution",
	} {
		t.Run(table, func(t *testing.T) {
			db, repo, owner, e := setUp(t)
			exec(t.Context(), t, db, "CREATE TRIGGER refuse BEFORE INSERT ON "+table+" BEGIN SELECT RAISE(ABORT, 'refused'); END")

			e.SessionID = "ses_o"
			require.ErrorContains(t, repo.Save(t.Context(), owner, e), want)

			kept, err := repo.OfTask(t.Context(), owner, e.TaskID)
			require.NoError(t, err)
			assert.Empty(t, kept[0].SessionID)
			assert.Len(t, kept[0].Parts, 1)
		})
	}
}

func TestWhatAnExecutionHeldIsReplacedOrTheSaveFails(t *testing.T) {
	db, repo, owner, e := setUp(t)
	exec(t.Context(), t, db, "CREATE TRIGGER refuse BEFORE DELETE ON task_execution_sites BEGIN SELECT RAISE(ABORT, 'refused'); END")

	require.ErrorContains(t, repo.Save(t.Context(), owner, e), "save what an execution holds")
}

func TestAnExecutionWhosePartsCannotBeReadIsAnError(t *testing.T) {
	for _, table := range []string{"task_execution_sites", "task_execution_subtasks", "task_execution_reviews"} {
		t.Run(table, func(t *testing.T) {
			db, repo, owner, e := setUp(t)
			exec(t.Context(), t, db, "DROP TABLE "+table)

			_, err := repo.OfTask(t.Context(), owner, e.TaskID)

			require.ErrorContains(t, err, "no such table")
		})
	}
}

func exec(ctx context.Context, t *testing.T, db *sql.DB, statement string) {
	t.Helper()
	_, err := db.ExecContext(ctx, statement)
	require.NoError(t, err)
}
