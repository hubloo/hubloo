package sqlite_test

import (
	"database/sql"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/project/projecttest"
	"github.com/hubloo/hubloo/internal/project/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	projecttest.Run(t, func(t *testing.T) projecttest.Repositories {
		db := sqlitetest.Open(t)
		return projecttest.Repositories{Users: usersqlite.New(db), Projects: sqlite.New(db)}
	})
}

// setUp returns a database, its project repository and its default user.
func setUp(t *testing.T) (*sql.DB, project.ProjectRepository, string) {
	t.Helper()
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	return db, sqlite.New(db), owner.ID
}

func TestFailuresOfTheDatabaseAreReturned(t *testing.T) {
	db, repo, owner := setUp(t)
	p := projecttest.Remote()
	_, err := repo.Ensure(t.Context(), owner, p)
	require.NoError(t, err)
	require.NoError(t, db.Close())

	_, err = repo.Ensure(t.Context(), owner, projecttest.Local())
	require.Error(t, err)
	_, err = repo.Get(t.Context(), owner, p.GetId())
	require.ErrorContains(t, err, "read a project")
	_, err = repo.List(t.Context(), owner)
	require.ErrorContains(t, err, "list the projects")
}

func TestEnsureFailsWhenTheProjectCannotBeWritten(t *testing.T) {
	db, repo, owner := setUp(t)
	_, err := db.ExecContext(t.Context(), `CREATE TRIGGER refuse_insert BEFORE INSERT ON projects
		BEGIN SELECT RAISE(ABORT, 'refused'); END`)
	require.NoError(t, err)
	p := projecttest.Local()

	_, err = repo.Ensure(t.Context(), owner, p)

	require.ErrorContains(t, err, "create a project")
	assert.Empty(t, p.GetId())
	assert.Equal(t, "/work/notes", p.GetFolder())
}

func TestACorruptRowIsAnError(t *testing.T) {
	db, repo, owner := setUp(t)
	_, err := repo.Ensure(t.Context(), owner, projecttest.Remote())
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "DROP INDEX projects_by_user")
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "ALTER TABLE projects DROP COLUMN created_at")
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "ALTER TABLE projects ADD COLUMN created_at TEXT DEFAULT 'never'")
	require.NoError(t, err)

	_, err = repo.List(t.Context(), owner)
	require.ErrorContains(t, err, "read a project")
	_, err = repo.Ensure(t.Context(), owner, projecttest.Remote())
	require.ErrorContains(t, err, "read a project")
}

func TestModuleProvidesTheRepository(t *testing.T) {
	var repo project.ProjectRepository
	fxtest.New(t, fx.Supply(sqlitetest.Open(t)), sqlite.Module, fx.Populate(&repo)).RequireStart().RequireStop()

	assert.NotNil(t, repo)
}
