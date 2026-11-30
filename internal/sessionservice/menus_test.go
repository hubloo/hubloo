package sessionservice

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// keptCommands reads the commands kept for key at now.
func keptCommands(t *testing.T, cache *menuCache, key menuKey, now time.Time) (*hubloov1.ListCommandsResponse, bool) {
	t.Helper()
	kept, ok := cache.get(key, now)
	if !ok {
		return nil, false
	}
	commands, ok := kept.(*hubloov1.ListCommandsResponse)
	require.True(t, ok)
	return commands, true
}

func TestAMenuIsKeptUntilItExpires(t *testing.T) {
	var cache menuCache
	now := time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)
	key := menuKey{menu: "commands", folder: "/work"}
	_, ok := cache.get(key, now)
	require.False(t, ok, "nothing is kept at first")

	listed := &hubloov1.ListCommandsResponse{Commands: []*hubloov1.Command{{Name: "review"}}}
	cache.put(key, listed, now)
	listed.Commands[0].Name = "changed after"

	got, ok := keptCommands(t, &cache, key, now.Add(menuTTL-time.Second))
	require.True(t, ok)
	assert.Equal(t, "review", got.GetCommands()[0].GetName(), "the cache keeps its own copy")
	got.Commands[0].Name = "changed by a reader"
	again, ok := keptCommands(t, &cache, key, now)
	require.True(t, ok)
	assert.Equal(t, "review", again.GetCommands()[0].GetName(), "each reader gets its own copy")

	cache.put(key, &hubloov1.ListCommandsResponse{Commands: []*hubloov1.Command{{Name: "review"}}}, now.Add(time.Minute))
	_, ok = cache.get(key, now.Add(menuTTL))
	assert.False(t, ok, "the same menu given again keeps its expiry")
	changed := &hubloov1.ListCommandsResponse{Commands: []*hubloov1.Command{{Name: "pdf"}}}
	cache.put(key, changed, now.Add(time.Minute))
	got, ok = keptCommands(t, &cache, key, now.Add(menuTTL))
	require.True(t, ok, "a menu that changed is kept anew")
	assert.Equal(t, "pdf", got.GetCommands()[0].GetName())

	_, ok = cache.get(key, now.Add(time.Minute+menuTTL))
	assert.False(t, ok, "an expired menu is not served")
	cache.put(menuKey{menu: "models"}, &hubloov1.ListModelsResponse{}, now.Add(time.Minute+menuTTL))
	assert.Len(t, cache.entries, 1, "the menus expired are forgotten")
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
