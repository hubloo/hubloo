package sqlite_test

import (
	"testing"

	"github.com/rs/zerolog"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	projectsqlite "github.com/hubloo/hubloo/internal/project/sqlite"
	"github.com/hubloo/hubloo/internal/search"
	"github.com/hubloo/hubloo/internal/search/searchtest"
	"github.com/hubloo/hubloo/internal/search/sqlite"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	searchtest.Run(t, func(t *testing.T) searchtest.Stores {
		db := sqlitetest.Open(t)
		return searchtest.Stores{
			Users: usersqlite.New(db), Sessions: sessionsqlite.New(db), Items: itemsqlite.New(db, zerolog.Nop()),
			Projects: projectsqlite.New(db), Index: sqlite.New(db),
			Crowd: func(t *testing.T, userID, sessionID, agent, text string) {
				t.Helper()
				_, err := db.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
					INSERT INTO items (id, session_id, user_id, position, content, text, agent_id, created_at, updated_at)
					SELECT ? || '_' || i, ?, ?, 1000000 + i, ?, ?, ?, 0, 0 FROM n`,
					sqlite.RecentItems+100, sessionID, sessionID, userID, encoded(t, agent, text), text, agent)
				require.NoError(t, err)
			},
		}
	})
}

// Only the most recent items holding the words are ranked: the best of them comes first, and an
// older one, however relevant, never comes back.
func TestTheBestOfTheMostRecentItemsAreRanked(t *testing.T) {
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	s := &hubloov1.Session{Kind: "claude_code", Title: "Session"}
	require.NoError(t, sessionsqlite.New(db).Create(t.Context(), owner.ID, s))
	_, err = db.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO items (id, session_id, user_id, position, content, text, created_at, updated_at)
		SELECT 'itm_' || i, ?, ?, i, x'', CASE
			WHEN i = 1 THEN 'needle needle needle'
			WHEN i = 200 THEN 'needle needle among few words'
			ELSE 'a needle lost among many other words of a long text, ' || i END, i, i
		FROM n`, sqlite.RecentItems+100, s.GetId(), owner.ID)
	require.NoError(t, err)

	hits, err := sqlite.New(db).Search(t.Context(), owner.ID, "needle", search.MaxLimit)

	require.NoError(t, err)
	require.NotEmpty(t, hits)
	assert.Equal(t, "itm_200", hits[0].GetItem().GetItemId(), "the best of the most recent")
	for _, hit := range hits {
		assert.NotEqual(t, "itm_1", hit.GetItem().GetItemId(), "older than the most recent")
	}
}

// The titles are ranked a few hundred at most: those of the small chats of the tasks, however many and
// however relevant, never take the place of the title of a session that shows.
func TestTheSmallChatsOfTheTasksTakeNoPlaceAmongTheTitles(t *testing.T) {
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	s := &hubloov1.Session{Kind: "claude_code", Title: "A needle lost among the many other words of a long title"}
	require.NoError(t, sessionsqlite.New(db).Create(t.Context(), owner.ID, s))
	_, err = db.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO sessions (id, user_id, machine_id, kind, title, state, cwd, settings, archived, created_at, updated_at, task_id, task_role)
		SELECT 'ses_' || i, ?, '', 'claude_code', 'needle', 0, '', x'', 0, i, i, 'tsk_1', ? FROM n`,
		sqlite.Candidates+1, owner.ID, hubloov1.TaskRole_TASK_ROLE_PANEL)
	require.NoError(t, err)

	hits, err := sqlite.New(db).Search(t.Context(), owner.ID, "needle", search.MaxLimit)

	require.NoError(t, err)
	require.Len(t, hits, 1)
	assert.Equal(t, s.GetId(), hits[0].GetSession().GetSessionId())
}

// Before the backfill of the agents reaches a session, its items all hold the session's own agent
// in agent_id: the agents of those of its sub-agents are read from their content, so that they
// neither match nor take the place of the items of its own agent, then and once it has run. A
// session the backfill has finished keeps being read by its agent_id meanwhile.
func TestTheItemsOfTheSubAgentsNeverMatchBeforeTheBackfillOfTheirAgents(t *testing.T) {
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	s := &hubloov1.Session{Kind: "claude_code", Title: "Session"}
	require.NoError(t, sessionsqlite.New(db).Create(t.Context(), owner.ID, s))
	_, err = db.ExecContext(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
		INSERT INTO items (id, session_id, user_id, position, content, text, created_at, updated_at)
		SELECT 'itm_' || i, ?, ?, i, CASE WHEN i = 1 THEN ? ELSE ? END, 'crowded word', i, i FROM n`,
		sqlite.RecentItems+100, s.GetId(), owner.ID, encoded(t, "", "crowded word"), encoded(t, "tu_1", "crowded word"))
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "INSERT INTO items_agent_pending (session_id, user_id) VALUES (?, ?)",
		s.GetId(), owner.ID)
	require.NoError(t, err)
	finished := &hubloov1.Session{Kind: "claude_code", Title: "Finished"}
	require.NoError(t, sessionsqlite.New(db).Create(t.Context(), owner.ID, finished))
	items := itemsqlite.New(db, zerolog.Nop())
	own := &hubloov1.Item{SessionId: finished.GetId(), Content: &hubloov1.Item_AgentText{
		AgentText: &hubloov1.AgentText{Text: "crowded word"},
	}}
	require.NoError(t, items.Upsert(t.Context(), owner.ID, own))
	require.NoError(t, items.Upsert(t.Context(), owner.ID, &hubloov1.Item{
		SessionId: finished.GetId(), AgentId: "tu_9",
		Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "crowded word"}},
	}))
	index := sqlite.New(db)

	hits, err := index.Search(t.Context(), owner.ID, "crowded", 0)
	require.NoError(t, err)
	assert.ElementsMatch(t, []string{"itm_1", own.GetId()}, itemIDs(hits))

	done, err := itemsqlite.BackfillAgents(t.Context(), db)
	require.NoError(t, err)
	require.Equal(t, 1, done)
	hits, err = index.Search(t.Context(), owner.ID, "crowded", 0)
	require.NoError(t, err)
	assert.ElementsMatch(t, []string{"itm_1", own.GetId()}, itemIDs(hits), "once the backfill kept their agents")
}

func TestFailuresOfTheDatabaseAreReturned(t *testing.T) {
	db := sqlitetest.Open(t)
	index := sqlite.New(db)
	require.NoError(t, db.Close())

	_, err := index.Search(t.Context(), "usr_1", "word", 0)

	require.ErrorContains(t, err, "search")
}

func TestModuleProvidesTheIndex(t *testing.T) {
	var index search.SearchIndex
	fxtest.New(t, fx.Supply(sqlitetest.Open(t)), sqlite.Module, fx.Populate(&index)).RequireStart().RequireStop()

	assert.NotNil(t, index)
}

// encoded is the content column of an item of agent holding text.
func encoded(t *testing.T, agent, text string) []byte {
	t.Helper()
	content, err := proto.Marshal(&hubloov1.Item{
		AgentId: agent, Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: text}},
	})
	require.NoError(t, err)
	return content
}

func itemIDs(hits []*hubloov1.SearchHit) []string {
	var ids []string
	for _, hit := range hits {
		if it := hit.GetItem(); it != nil {
			ids = append(ids, it.GetItemId())
		}
	}
	return ids
}
