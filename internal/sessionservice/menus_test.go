package sessionservice

import (
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/menu"
	menusqlite "github.com/hubloo/hubloo/internal/menu/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

// menuRepository returns a repository of menus and the user they may be kept for.
func menuRepository(t *testing.T) (menu.MenuRepository, string) {
	t.Helper()
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	return menusqlite.New(db), owner.ID
}

// keptCommands reads the commands kept for key, and when they were refreshed.
func keptCommands(t *testing.T, cache *menuCache, key menuKey) (*hubloov1.ListCommandsResponse, time.Time, bool) {
	t.Helper()
	kept, refreshed, ok := cache.get(t.Context(), key)
	if !ok {
		return nil, time.Time{}, false
	}
	commands, ok := kept.(*hubloov1.ListCommandsResponse)
	require.True(t, ok)
	return commands, refreshed, true
}

func TestAMenuIsKeptHoweverOld(t *testing.T) {
	repository, owner := menuRepository(t)
	cache := newMenuCache(repository, zerolog.Nop())
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	key := menuKey{menu: menuCommands, userID: owner, folder: "/work"}
	_, _, ok := cache.get(t.Context(), key)
	require.False(t, ok, "nothing is kept at first")

	listed := &hubloov1.ListCommandsResponse{Commands: []*hubloov1.Command{{Name: "review"}}}
	cache.put(t.Context(), key, listed, now, true)
	listed.Commands[0].Name = "changed after"

	got, refreshed, ok := keptCommands(t, cache, key)
	require.True(t, ok)
	assert.Equal(t, "review", got.GetCommands()[0].GetName(), "the cache keeps its own copy")
	assert.Equal(t, now, refreshed)
	got.Commands[0].Name = "changed by a reader"
	again, _, ok := keptCommands(t, cache, key)
	require.True(t, ok)
	assert.Equal(t, "review", again.GetCommands()[0].GetName(), "each reader gets its own copy")
}

func TestOnlyAnAgentAsideOrAChangedMenuRefreshesAMenu(t *testing.T) {
	repository, owner := menuRepository(t)
	cache := newMenuCache(repository, zerolog.Nop())
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	key := menuKey{menu: menuCommands, userID: owner, folder: "/work"}
	review := &hubloov1.ListCommandsResponse{Commands: []*hubloov1.Command{{Name: "review"}}}
	cache.put(t.Context(), key, review, now, true)

	cache.put(t.Context(), key, review, now.Add(time.Hour), false)
	_, refreshed, _ := keptCommands(t, cache, key)
	assert.Equal(t, now, refreshed, "the agent of a session giving the same menu again keeps its time")

	cache.put(t.Context(), key, review, now.Add(time.Hour), true)
	_, refreshed, _ = keptCommands(t, cache, key)
	assert.Equal(t, now.Add(time.Hour), refreshed, "an agent aside refreshes it")

	pdf := &hubloov1.ListCommandsResponse{Commands: []*hubloov1.Command{{Name: "pdf"}}}
	cache.put(t.Context(), key, pdf, now.Add(2*time.Hour), false)
	got, refreshed, _ := keptCommands(t, cache, key)
	assert.Equal(t, "pdf", got.GetCommands()[0].GetName())
	assert.Equal(t, now.Add(2*time.Hour), refreshed, "a menu that changed is kept anew")
}

func TestAMenuKeptOutlivesTheService(t *testing.T) {
	repository, owner := menuRepository(t)
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	models := menuKey{menu: menuModels, userID: owner, folder: "/work"}
	commands := menuKey{menu: menuCommands, userID: owner, folder: "/work"}
	first := newMenuCache(repository, zerolog.Nop())
	first.put(t.Context(), models, &hubloov1.ListModelsResponse{Models: []*hubloov1.Model{{Id: "opus"}}}, now, true)
	first.put(t.Context(), commands, &hubloov1.ListCommandsResponse{Commands: []*hubloov1.Command{{Name: "review"}}}, now, true)

	restarted := newMenuCache(repository, zerolog.Nop())
	kept, refreshed, ok := restarted.get(t.Context(), models)
	require.True(t, ok)
	got, ok := kept.(*hubloov1.ListModelsResponse)
	require.True(t, ok)
	assert.Equal(t, "opus", got.GetModels()[0].GetId())
	assert.True(t, now.Equal(refreshed))
	listed, _, ok := keptCommands(t, restarted, commands)
	require.True(t, ok)
	assert.Equal(t, "review", listed.GetCommands()[0].GetName())
	_, _, ok = restarted.get(t.Context(), menuKey{menu: menuCommands, userID: owner, folder: "/elsewhere"})
	assert.False(t, ok)
}

func TestAMenuThatCannotBeReadIsNotServed(t *testing.T) {
	repository, owner := menuRepository(t)
	key := menuKey{menu: menuModels, userID: owner, folder: "/work"}
	require.NoError(t, repository.Put(t.Context(), owner, menu.Menu{Key: key.stored(), Data: []byte{0xff}, RefreshedAt: time.Now()}))
	unknown := menuKey{menu: "other", userID: owner}
	require.NoError(t, repository.Put(t.Context(), owner, menu.Menu{Key: unknown.stored(), RefreshedAt: time.Now()}))
	cache := newMenuCache(repository, zerolog.Nop())

	_, _, ok := cache.get(t.Context(), key)
	assert.False(t, ok, "a menu that does not decode")
	_, _, ok = cache.get(t.Context(), unknown)
	assert.False(t, ok, "a menu of no known kind")
}

func TestAFailingRepositoryLeavesTheMenusInMemory(t *testing.T) {
	db := sqlitetest.Open(t)
	cache := newMenuCache(menusqlite.New(db), zerolog.Nop())
	require.NoError(t, db.Close())
	key := menuKey{menu: menuCommands, userID: "usr_1", folder: "/work"}

	_, _, ok := cache.get(t.Context(), key)
	require.False(t, ok)
	cache.put(t.Context(), key, &hubloov1.ListCommandsResponse{Commands: []*hubloov1.Command{{Name: "review"}}}, time.Now(), true)

	got, _, ok := keptCommands(t, cache, key)
	require.True(t, ok)
	assert.Equal(t, "review", got.GetCommands()[0].GetName())
}

func TestOnlyTheEnvironmentAndTheSettingsOfClaudeCodeChangeTheMenus(t *testing.T) {
	base := &hubloov1.SessionSettings{Env: map[string]string{"A": "1", "B": "2"}, ClaudeSettingsJson: "{}"}
	same := proto.CloneOf(base)
	same.Model, same.Effort, same.PermissionMode = "opus", "high", "plan"
	otherEnv := proto.CloneOf(base)
	otherEnv.Env["B"] = "3"
	otherSettings := proto.CloneOf(base)
	otherSettings.ClaudeSettingsJson = `{"plugins":[]}`

	assert.Equal(t, menuSettings(base), menuSettings(same))
	assert.NotEqual(t, menuSettings(base), menuSettings(otherEnv))
	assert.NotEqual(t, menuSettings(base), menuSettings(otherSettings))
}
