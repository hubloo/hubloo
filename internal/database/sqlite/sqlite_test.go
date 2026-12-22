package sqlite_test

import (
	"bytes"
	"context"
	"crypto/rand"
	"database/sql"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"testing/fstest"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/database/migrations"
	"github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/datadir"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/keystore"
)

func newKey(t *testing.T) []byte {
	t.Helper()
	key := make([]byte, keystore.KeySize)
	_, err := rand.Read(key)
	require.NoError(t, err)
	return key
}

func open(t *testing.T, path string, key []byte) *sql.DB {
	t.Helper()
	db, err := sqlite.Open(t.Context(), path, key)
	require.NoError(t, err)
	t.Cleanup(func() { _ = db.Close() })
	return db
}

func pragma(t *testing.T, db *sql.DB, name string) string {
	t.Helper()
	var value string
	require.NoError(t, db.QueryRowContext(t.Context(), "PRAGMA "+name).Scan(&value))
	return value
}

func TestOpenSetsUpEachConnection(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "a folder with spaces", "..", "hubloo.db"), newKey(t))

	assert.Equal(t, "wal", pragma(t, db, "journal_mode"))
	assert.Equal(t, "1", pragma(t, db, "foreign_keys"))
	assert.Equal(t, "1", pragma(t, db, "secure_delete"))
	assert.Equal(t, "2", pragma(t, db, "synchronous"))
	assert.Equal(t, "60000", pragma(t, db, "busy_timeout"))
	_, err := db.ExecContext(t.Context(), "CREATE VIRTUAL TABLE probe USING fts5 (text)")
	require.NoError(t, err)
}

func TestATransactionTakesTheWriteLockWhenItBegins(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "hubloo.db"), newKey(t))
	first, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	t.Cleanup(func() { _ = first.Rollback() })

	ctx, cancel := context.WithTimeout(t.Context(), 200*time.Millisecond)
	defer cancel()
	second, err := db.BeginTx(ctx, nil)
	if err == nil {
		_ = second.Rollback()
	}

	require.Error(t, err)
}

func TestOpenAcceptsAPathWithSpaces(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "Application Support & 100% more")
	require.NoError(t, os.Mkdir(dir, 0o700))

	open(t, filepath.Join(dir, "hubloo.db"), newKey(t))

	_, err := os.Stat(filepath.Join(dir, "hubloo.db"))
	require.NoError(t, err)
}

// assertOwnerOnly checks the directory is 0700 and every file in it 0600.
func assertOwnerOnly(t *testing.T, dir string) {
	t.Helper()
	info, err := os.Stat(dir)
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o700), info.Mode().Perm())
	entries, err := os.ReadDir(dir)
	require.NoError(t, err)
	require.NotEmpty(t, entries)
	for _, entry := range entries {
		info, err := entry.Info()
		require.NoError(t, err)
		assert.Equal(t, os.FileMode(0o600), info.Mode().Perm(), entry.Name())
	}
}

func TestEveryFileOfTheDirectoryIsTheOwnersAfterAWrite(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	db := open(t, filepath.Join(dir, "hubloo.db"), newKey(t))
	_, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "INSERT INTO users (id, name, created_at) VALUES ('usr_1', 'a', 0)")
	require.NoError(t, err)

	_, err = os.Stat(filepath.Join(dir, "hubloo.db-shm"))
	require.NoError(t, err)
	assertOwnerOnly(t, dir)
}

func TestTheSharedMemoryStaysTheOwnersWhenSQLiteCreatesItAgain(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	db := open(t, filepath.Join(dir, "hubloo.db"), newKey(t))
	_, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)
	require.NoError(t, err)
	// With no idle connection, each statement closes the last one, which deletes the shared
	// memory; the next connection creates it again.
	db.SetMaxIdleConns(0)
	_, err = db.ExecContext(t.Context(), "INSERT INTO users (id, name, created_at) VALUES ('usr_1', 'a', 0)")
	require.NoError(t, err)
	_, err = os.Stat(filepath.Join(dir, "hubloo.db-shm"))
	require.ErrorIs(t, err, os.ErrNotExist)

	conn, err := db.Conn(t.Context())
	require.NoError(t, err)
	t.Cleanup(func() { _ = conn.Close() })
	_, err = conn.ExecContext(t.Context(), "INSERT INTO users (id, name, created_at) VALUES ('usr_2', 'b', 0)")
	require.NoError(t, err)

	assertOwnerOnly(t, dir)
}

func TestOpenTakesBackFilesLeftWider(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	path := filepath.Join(dir, "hubloo.db")
	key := newKey(t)
	db := open(t, path, key)
	_, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)
	require.NoError(t, err)
	require.NoError(t, db.Close())
	require.NoError(t, os.Chmod(dir, 0o755))
	require.NoError(t, os.Chmod(path, 0o644))
	require.NoError(t, os.WriteFile(path+"-shm", nil, 0o644))
	require.NoError(t, os.Chmod(path+"-shm", 0o644))

	open(t, path, key)

	assertOwnerOnly(t, dir)
}

func TestOpenFailsWhenTheDatabaseCannotBeCreated(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hubloo.db")
	require.NoError(t, os.Mkdir(path, 0o700))

	_, err := sqlite.Open(t.Context(), path, newKey(t))

	require.ErrorContains(t, err, "create the database")
}

func TestOpenRefusesAKeyOfTheWrongSize(t *testing.T) {
	_, err := sqlite.Open(t.Context(), filepath.Join(t.TempDir(), "hubloo.db"), []byte("short"))

	require.ErrorIs(t, err, keystore.ErrInvalidKey)
}

func TestOpenRefusesTheWrongKey(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hubloo.db")
	db := open(t, path, newKey(t))
	_, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)
	require.NoError(t, err)
	require.NoError(t, db.Close())

	_, err = sqlite.Open(t.Context(), path, newKey(t))

	require.Error(t, err)
}

func TestTheFilesHoldNoPlaintext(t *testing.T) {
	dir := t.TempDir()
	db := open(t, filepath.Join(dir, "hubloo.db"), newKey(t))
	_, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)
	require.NoError(t, err)
	marker := "a-secret-only-the-key-reveals"
	_, err = db.ExecContext(t.Context(), "INSERT INTO users (id, name, created_at) VALUES ('usr_1', ?, 0)", marker)
	require.NoError(t, err)

	files, err := filepath.Glob(filepath.Join(dir, "hubloo.db*"))
	require.NoError(t, err)
	require.NotEmpty(t, files)
	for _, file := range files {
		data, err := os.ReadFile(file)
		require.NoError(t, err)
		assert.NotContains(t, string(data), marker, file)
		assert.NotContains(t, string(data), "SQLite format 3", file)
		assert.NotContains(t, string(data), "CREATE TABLE", file)
	}
	require.NoError(t, db.Close())
	data, err := os.ReadFile(filepath.Join(dir, "hubloo.db"))
	require.NoError(t, err)
	assert.False(t, bytes.Contains(data, []byte(marker)))
}

func TestMigrateAppliesEachMigrationOnce(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "hubloo.db"), newKey(t))

	first, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)
	require.NoError(t, err)
	second, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)
	require.NoError(t, err)

	assert.Equal(t, []string{
		"0001_create_users", "0002_create_sessions", "0003_create_items", "0004_create_events",
		"0005_create_search_index", "0006_list_pending_permissions", "0007_index_search_prefixes",
		"0008_create_projects", "0009_create_read_cursors", "0010_drop_sessions_unread", "0011_add_sessions_agent_columns", "0012_create_commands", "0013_create_history_imports", "0014_create_machine_user_settings",
		"0015_index_touched_paths",
		"0016_create_deleted_conversations", "0017_index_events_by_session", "0018_secure_delete_search",
		"0019_add_sessions_forked_from", "0020_localize_projects_of_local_remotes",
		"0021_add_machine_user_settings_followed_at", "0022_create_user_limits", "0023_create_menus",
		"0024_index_sessions_by_update", "0025_purge_sessions_in_background", "0026_add_items_agent_id",
		"0027_add_items_agent_pending_read", "0028_add_sessions_archived_automatically", "0029_create_user_keys",
		"0030_add_users_deleted", "0031_add_sessions_worksite", "0032_create_cards",
		"0033_create_tasks", "0034_add_task_intentions", "0035_add_sessions_task",
		"0036_create_task_executions", "0037_add_sessions_task_start", "0038_add_task_blocked_reason",
	}, first)
	assert.Empty(t, second)
	var count int
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT count(*) FROM schema_migrations").Scan(&count))
	assert.Equal(t, len(first), count)
	for _, index := range []string{"sessions_search", "items_search", "session_paths_search"} {
		var secure int
		require.NoError(t, db.QueryRowContext(t.Context(),
			"SELECT v FROM "+index+"_config WHERE k = 'secure-delete'").Scan(&secure), index)
		assert.Equal(t, 1, secure, index)
	}
}

func TestMigrateDropsThePendingPermissionOfASessionAndKeepsTheSession(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "hubloo.db"), newKey(t))
	before := fstest.MapFS{}
	for _, version := range []string{
		"0001_create_users", "0002_create_sessions", "0003_create_items", "0004_create_events",
		"0005_create_search_index",
	} {
		data, err := fs.ReadFile(migrations.SQLite, "sqlite/"+version+".sql")
		require.NoError(t, err)
		before["sqlite/"+version+".sql"] = &fstest.MapFile{Data: data}
	}
	_, err := sqlite.Migrate(t.Context(), db, before)
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), `INSERT INTO users (id, name, created_at) VALUES ('usr_1', 'me', 1);
		INSERT INTO sessions (id, user_id, machine_id, kind, title, state, cwd, settings, unread, archived,
			pending_permission, created_at, updated_at)
		VALUES ('ses_1', 'usr_1', 'mch_1', 'claude_code', 'Fix it', 3, '/code', x'', 0, 0, x'0a0572657131', 1, 1)`)
	require.NoError(t, err)

	applied, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)

	require.NoError(t, err)
	assert.Contains(t, applied, "0006_list_pending_permissions")
	var title string
	var pending []byte
	require.NoError(t, db.QueryRowContext(t.Context(),
		"SELECT title, pending_permissions FROM sessions WHERE id = 'ses_1'").Scan(&title, &pending))
	assert.Equal(t, "Fix it", title)
	assert.Nil(t, pending)
	var found int
	require.NoError(t, db.QueryRowContext(t.Context(),
		"SELECT count(*) FROM sessions_search WHERE sessions_search MATCH 'fix'").Scan(&found))
	assert.Equal(t, 1, found, "the search index still finds the session")
}

func TestMigrateRefusesADatabaseANewerBuildMigrated(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "hubloo.db"), newKey(t))
	newer := fstest.MapFS{
		"sqlite/0001_fine.sql":  {Data: []byte("CREATE TABLE a (id TEXT)")},
		"sqlite/0002_later.sql": {Data: []byte("CREATE TABLE b (id TEXT)")},
	}
	_, err := sqlite.Migrate(t.Context(), db, newer)
	require.NoError(t, err)
	older := fstest.MapFS{
		"sqlite/0001_fine.sql":      newer["sqlite/0001_fine.sql"],
		"sqlite/0002_different.sql": {Data: []byte("CREATE TABLE c (id TEXT)")},
	}

	applied, err := sqlite.Migrate(t.Context(), db, older)

	require.ErrorIs(t, err, sqlite.ErrUnknownMigration)
	require.ErrorContains(t, err, "0002_later")
	assert.Empty(t, applied)
	_, err = db.ExecContext(t.Context(), "SELECT * FROM c")
	require.Error(t, err, "nothing was applied")
}

func TestTheSearchIndexesKeepTheirRowsWhenTheyIndexThePrefixes(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "hubloo.db"), newKey(t))
	before := fstest.MapFS{}
	for _, name := range []string{"0001_create_users", "0002_create_sessions", "0003_create_items", "0005_create_search_index"} {
		data, err := fs.ReadFile(migrations.SQLite, "sqlite/"+name+".sql")
		require.NoError(t, err)
		before["sqlite/"+name+".sql"] = &fstest.MapFile{Data: data}
	}
	_, err := sqlite.Migrate(t.Context(), db, before)
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), `INSERT INTO users (id, name, created_at) VALUES ('usr_1', 'me', 0);
		INSERT INTO sessions (id, user_id, machine_id, kind, title, state, cwd, settings, unread, archived,
			created_at, updated_at) VALUES ('ses_1', 'usr_1', '', '', 'Prefixes kept', 0, '', x'', 0, 0, 0, 0);
		INSERT INTO items (id, session_id, user_id, position, content, text, created_at, updated_at)
			VALUES ('itm_1', 'ses_1', 'usr_1', 1, x'', 'the rebuilt index', 0, 0)`)
	require.NoError(t, err)

	applied, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)

	require.NoError(t, err)
	assert.Contains(t, applied, "0007_index_search_prefixes")
	for table, query := range map[string]string{"sessions_search": "pr*", "items_search": "re*"} {
		var count int
		require.NoError(t, db.QueryRowContext(t.Context(),
			"SELECT count(*) FROM "+table+" WHERE "+table+" MATCH ?", query).Scan(&count))
		assert.Equal(t, 1, count, table)
		_, err := db.ExecContext(t.Context(), "INSERT INTO "+table+" ("+table+", rank) VALUES ('integrity-check', 1)")
		require.NoError(t, err, table)
	}
}

func TestTheTouchedPathsWaitForTheirBackfillAndTheProjectsAreIndexed(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "hubloo.db"), newKey(t))
	before := fstest.MapFS{}
	entries, err := fs.ReadDir(migrations.SQLite, "sqlite")
	require.NoError(t, err)
	for _, entry := range entries {
		if entry.Name() >= "0015" {
			break
		}
		data, err := fs.ReadFile(migrations.SQLite, "sqlite/"+entry.Name())
		require.NoError(t, err)
		before["sqlite/"+entry.Name()] = &fstest.MapFile{Data: data}
	}
	_, err = sqlite.Migrate(t.Context(), db, before)
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), `INSERT INTO users (id, name, created_at) VALUES ('usr_1', 'me', 0);
		INSERT INTO sessions (id, user_id, machine_id, kind, title, state, cwd, settings, archived,
			created_at, updated_at) VALUES
			('ses_1', 'usr_1', '', '', 'With items', 0, '/code/shop', x'', 0, 0, 0),
			('ses_2', 'usr_1', '', '', 'Without items', 0, '/code/shop', x'', 0, 0, 0);
		INSERT INTO items (id, session_id, user_id, position, content, text, created_at, updated_at)
			VALUES ('itm_1', 'ses_1', 'usr_1', 1, x'', '', 0, 0);
		INSERT INTO projects (id, user_id, name, remote, folder, created_at, updated_at)
			VALUES ('prj_1', 'usr_1', 'storefront', '', '/code/shop', 0, 0)`)
	require.NoError(t, err)

	applied, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)

	require.NoError(t, err)
	assert.Contains(t, applied, "0015_index_touched_paths")
	var pending string
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT group_concat(session_id) FROM session_paths_pending").Scan(&pending))
	assert.Equal(t, "ses_1", pending, "only a session with items has paths to find")
	var project string
	require.NoError(t, db.QueryRowContext(t.Context(),
		"SELECT project_id FROM projects_search WHERE projects_search MATCH 'store*'").Scan(&project))
	assert.Equal(t, "prj_1", project)
	_, err = db.ExecContext(t.Context(), "UPDATE projects SET name = 'boutique' WHERE id = 'prj_1'")
	require.NoError(t, err)
	require.NoError(t, db.QueryRowContext(t.Context(),
		"SELECT group_concat(name) FROM projects_search WHERE project_id = 'prj_1'").Scan(&project))
	assert.Equal(t, "boutique", project)
	_, err = db.ExecContext(t.Context(), "DELETE FROM projects WHERE id = 'prj_1'")
	require.NoError(t, err)
	var left int
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT count(*) FROM projects_search").Scan(&left))
	assert.Zero(t, left, "the index follows the projects")
}

func TestTheSessionsWithItemsWaitForTheBackfillOfTheirAgents(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "hubloo.db"), newKey(t))
	before := fstest.MapFS{}
	entries, err := fs.ReadDir(migrations.SQLite, "sqlite")
	require.NoError(t, err)
	for _, entry := range entries {
		if entry.Name() >= "0026" {
			break
		}
		data, err := fs.ReadFile(migrations.SQLite, "sqlite/"+entry.Name())
		require.NoError(t, err)
		before["sqlite/"+entry.Name()] = &fstest.MapFile{Data: data}
	}
	_, err = sqlite.Migrate(t.Context(), db, before)
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), `INSERT INTO users (id, name, created_at) VALUES ('usr_1', 'me', 0);
		INSERT INTO sessions (id, user_id, machine_id, kind, title, state, cwd, settings, archived,
			created_at, updated_at) VALUES
			('ses_1', 'usr_1', '', '', 'With items', 0, '', x'', 0, 0, 0),
			('ses_2', 'usr_1', '', '', 'Without items', 0, '', x'', 0, 0, 0);
		INSERT INTO items (id, session_id, user_id, position, content, text, created_at, updated_at)
			VALUES ('itm_1', 'ses_1', 'usr_1', 1, x'2a0161', '', 0, 0)`)
	require.NoError(t, err)

	applied, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)

	require.NoError(t, err)
	assert.Contains(t, applied, "0026_add_items_agent_id")
	var pending, agent string
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT group_concat(session_id) FROM items_agent_pending").Scan(&pending))
	assert.Equal(t, "ses_1", pending, "only a session with items has agents to find")
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT agent_id FROM items").Scan(&agent))
	assert.Empty(t, agent, "the backfill of the service reads the agent, not the migration")
}

func TestItemAgentReadsTheAgentOfAnEncodedItem(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "hubloo.db"), newKey(t))
	encode := func(it *hubloov1.Item) []byte {
		content, err := proto.Marshal(it)
		require.NoError(t, err)
		return content
	}
	own := encode(&hubloov1.Item{Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "done"}}})
	sub := encode(&hubloov1.Item{AgentId: "tu_1", Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
		Name: "Read", Output: strings.Repeat("output ", 20_000),
	}}})
	another := encode(&hubloov1.Item{AgentId: "tu_2"})

	for name, test := range map[string]struct {
		content []byte
		agent   string
	}{
		"of the session's own agent":     {own, ""},
		"of a sub-agent":                 {sub, "tu_1"},
		"of a sub-agent after a content": {append(slices.Clone(own), another...), "tu_2"},
		"named twice, the last wins":     {append(slices.Clone(sub), another...), "tu_2"},
		"empty":                          {[]byte{}, ""},
		"cut in a content":               {sub[:len(sub)-1], ""},
		"cut in its agent":               {another[:len(another)-1], ""},
		"of an invalid field":            {[]byte{0}, ""},
	} {
		var agent string
		require.NoError(t, db.QueryRowContext(t.Context(), "SELECT item_agent(?)", test.content).Scan(&agent), name)
		assert.Equal(t, test.agent, agent, name)
	}
}

func TestTheProjectsOfALocalRemoteBecomeTheProjectsOfTheirFolder(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "hubloo.db"), newKey(t))
	before := fstest.MapFS{}
	entries, err := fs.ReadDir(migrations.SQLite, "sqlite")
	require.NoError(t, err)
	for _, entry := range entries {
		if entry.Name() >= "0020" {
			break
		}
		data, err := fs.ReadFile(migrations.SQLite, "sqlite/"+entry.Name())
		require.NoError(t, err)
		before["sqlite/"+entry.Name()] = &fstest.MapFile{Data: data}
	}
	_, err = sqlite.Migrate(t.Context(), db, before)
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), `INSERT INTO users (id, name, created_at) VALUES ('usr_1', 'me', 0), ('usr_2', 'other', 0);
		INSERT INTO projects (id, user_id, name, remote, folder, created_at, updated_at) VALUES
			('prj_path', 'usr_1', 'api', '/srv/git/api', '/code/api-local', 0, 0),
			('prj_hosted', 'usr_1', 'repo', 'github.com/owner/repo', '/code/repo', 0, 0),
			('prj_web', 'usr_1', 'web', '', '/code/web', 0, 0),
			('prj_web_file', 'usr_1', 'web', '/srv/git/web', '/code/web', 0, 0),
			('prj_helper', 'usr_1', 'x', 'ext/:sh -c x', '/code/tool', 0, 0),
			('prj_old', 'usr_1', 'a', '/srv/a', '/code/dup', 0, 1),
			('prj_new', 'usr_1', 'b', '/srv/b', '/code/dup', 0, 2),
			('prj_other', 'usr_2', 'web', '/srv/git/web', '/code/web', 0, 0)`)
	require.NoError(t, err)

	applied, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)

	require.NoError(t, err)
	assert.Contains(t, applied, "0020_localize_projects_of_local_remotes")
	rows, err := db.QueryContext(t.Context(), "SELECT id, name, remote, folder FROM projects ORDER BY id")
	require.NoError(t, err)
	defer func() { _ = rows.Close() }()
	var got []string
	for rows.Next() {
		var id, name, remote, folder string
		require.NoError(t, rows.Scan(&id, &name, &remote, &folder))
		got = append(got, strings.Join([]string{id, name, remote, folder}, "|"))
	}
	require.NoError(t, rows.Err())
	assert.Equal(t, []string{
		"prj_helper|tool||/code/tool",
		"prj_hosted|repo|github.com/owner/repo|/code/repo",
		"prj_new|dup||/code/dup",
		"prj_other|web||/code/web",
		"prj_path|api-local||/code/api-local",
		"prj_web|web||/code/web",
	}, got, "a folder keeps one local project, of each user; a hosted remote stays")
	var indexed int
	require.NoError(t, db.QueryRowContext(t.Context(),
		"SELECT count(*) FROM projects_search WHERE projects_search MATCH 'tool'").Scan(&indexed))
	assert.Equal(t, 1, indexed, "the search finds the new names")
}

func TestMigrateStopsAtABrokenMigration(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "hubloo.db"), newKey(t))
	fsys := fstest.MapFS{
		"sqlite/0002_broken.sql": {Data: []byte("CREATE TABLE b (")},
		"sqlite/0001_fine.sql":   {Data: []byte("CREATE TABLE a (id TEXT)")},
		"sqlite/0003_later.sql":  {Data: []byte("CREATE TABLE c (id TEXT)")},
	}

	applied, err := sqlite.Migrate(t.Context(), db, fsys)

	require.ErrorContains(t, err, "0002_broken")
	assert.Equal(t, []string{"0001_fine"}, applied)
	var count int
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT count(*) FROM schema_migrations").Scan(&count))
	assert.Equal(t, 1, count)
}

func TestMigrateFailsOnAClosedDatabase(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "hubloo.db"), newKey(t))
	require.NoError(t, db.Close())

	_, err := sqlite.Migrate(t.Context(), db, migrations.SQLite)

	require.Error(t, err)
}

func TestMigrateFailsWhenAMigrationCannotBeRead(t *testing.T) {
	db := open(t, filepath.Join(t.TempDir(), "hubloo.db"), newKey(t))

	_, err := sqlite.Migrate(t.Context(), db, unreadable{fstest.MapFS{"sqlite/0001_a.sql": {}}})

	require.ErrorContains(t, err, "read")
}

func TestSQLiteTestOpensAMigratedDatabase(t *testing.T) {
	db := sqlitetest.Open(t)

	var count int
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT count(*) FROM schema_migrations").Scan(&count))
	assert.Positive(t, count)
}

// unreadable lists its files but fails to read them.
type unreadable struct{ fstest.MapFS }

func (unreadable) ReadFile(string) ([]byte, error) { return nil, errors.New("unreadable") }

type keyStore struct {
	key []byte
	err error
}

func (k keyStore) Key(context.Context) ([]byte, error) { return k.key, k.err }

func start(t *testing.T, cfg config.Config, keys keystore.KeyStore) (*fx.App, error) {
	t.Helper()
	app := fx.New(
		fx.Supply(cfg, zerolog.Nop(), datadir.Lock{Dir: cfg.DataDir}),
		fx.Provide(func() keystore.KeyStore { return keys }),
		sqlite.Module,
		fx.NopLogger,
	)
	if err := app.Err(); err != nil {
		return app, err
	}
	return app, app.Start(t.Context())
}

func TestModuleOpensAndMigratesAtStart(t *testing.T) {
	cfg := config.Config{DataDir: filepath.Join(t.TempDir(), "data")}
	keys := keyStore{key: newKey(t)}
	var db *sql.DB
	app := fxtest.New(t,
		fx.Supply(cfg, zerolog.Nop(), datadir.Lock{Dir: cfg.DataDir}),
		fx.Provide(func() keystore.KeyStore { return keys }),
		sqlite.Module,
		fx.Populate(&db),
	)
	app.RequireStart()

	var count int
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT count(*) FROM users").Scan(&count))
	app.RequireStop()
	require.Error(t, db.PingContext(t.Context()))
	info, err := os.Stat(cfg.DataDir)
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o700), info.Mode().Perm())

	again, err := start(t, cfg, keys)
	require.NoError(t, err)
	require.NoError(t, again.Stop(t.Context()))
}

func TestModuleFailsWithoutAKey(t *testing.T) {
	_, err := start(t, config.Config{DataDir: t.TempDir()}, keyStore{err: errors.New("no key")})

	require.ErrorContains(t, err, "key of the database")
}

func TestModuleFailsWithAKeyOfTheWrongSize(t *testing.T) {
	_, err := start(t, config.Config{DataDir: t.TempDir()}, keyStore{key: []byte("short")})

	require.ErrorIs(t, err, keystore.ErrInvalidKey)
}

func TestModuleFailsWithTheWrongKey(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	app, err := start(t, cfg, keyStore{key: newKey(t)})
	require.NoError(t, err)
	require.NoError(t, app.Stop(t.Context()))

	_, err = start(t, cfg, keyStore{key: newKey(t)})

	require.ErrorContains(t, err, "open the database")
}

func TestModuleFailsWhenTheDirectoryCannotBeCreated(t *testing.T) {
	file := filepath.Join(t.TempDir(), "file")
	require.NoError(t, os.WriteFile(file, nil, 0o600))

	_, err := start(t, config.Config{DataDir: filepath.Join(file, "data")}, keyStore{key: newKey(t)})

	require.ErrorContains(t, err, "directory of the database")
}

func TestModuleFailsOnABrokenSchema(t *testing.T) {
	cfg := config.Config{DataDir: t.TempDir()}
	key := newKey(t)
	db := open(t, cfg.DatabasePath(), key)
	_, err := db.ExecContext(t.Context(), "CREATE TABLE users (id TEXT)")
	require.NoError(t, err)
	require.NoError(t, db.Close())

	_, err = start(t, cfg, keyStore{key: key})

	require.ErrorContains(t, err, "0001_create_users")
}
