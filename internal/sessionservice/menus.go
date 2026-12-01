package sessionservice

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/menu"
)

// menuStaleAfter is how long the menus an agent gave are served without asking an agent again.
// Past it they are still served at once, while an agent refreshes them in the background: starting
// one takes seconds, and what the menus list changes only when the user installs or removes
// something.
const menuStaleAfter = 5 * time.Minute

// MenuRetention is how long the menus of an agent, a folder and settings are kept without being
// refreshed: by then the agent was likely updated, or the folder left.
const MenuRetention = 30 * 24 * time.Hour

// menuKey names what a menu depends on: the agent, the machine and the folder it runs in, and the
// settings that change what it offers. The model, the effort and the mode change none of it.
type menuKey struct {
	menu, userID, machineID, kind, agent, folder string
	settings                                     [sha256.Size]byte
}

// String names what the key names, the settings by their digest.
func (k menuKey) String() string {
	return strings.Join([]string{k.menu, k.userID, k.machineID, k.kind, k.agent, k.folder, hex.EncodeToString(k.settings[:])}, "\x00")
}

// stored is the key the repository keeps the menu under: a digest, which keeps the folder and the
// agent out of the index and every key the same length.
func (k menuKey) stored() string {
	digest := sha256.Sum256([]byte(k.String()))
	return hex.EncodeToString(digest[:])
}

// newMenu returns an empty menu of the kind the key names, nil for an unknown one.
func newMenu(key menuKey) proto.Message {
	switch key.menu {
	case menuModels:
		return &hubloov1.ListModelsResponse{}
	case menuCommands:
		return &hubloov1.ListCommandsResponse{}
	}
	return nil
}

type menuEntry struct {
	menu      proto.Message
	refreshed time.Time
}

// menuCache keeps the menus agents gave, in memory and in the repository, so that the menus of a
// session open at once, even once the service started again.
type menuCache struct {
	repository menu.MenuRepository
	log        zerolog.Logger

	mu      sync.Mutex
	entries map[menuKey]menuEntry
}

func newMenuCache(repository menu.MenuRepository, log zerolog.Logger) *menuCache {
	return &menuCache{repository: repository, log: log, entries: map[menuKey]menuEntry{}}
}

// get returns a copy of the menu kept for key and when an agent last gave it, however long ago.
// A menu the memory lacks is read from the repository.
func (c *menuCache) get(ctx context.Context, key menuKey) (proto.Message, time.Time, bool) {
	c.mu.Lock()
	entry, ok := c.entries[key]
	c.mu.Unlock()
	if ok {
		return proto.Clone(entry.menu), entry.refreshed, true
	}
	kept, err := c.repository.Get(ctx, key.userID, key.stored())
	if err != nil {
		if !errors.Is(err, menu.ErrNotFound) {
			c.log.Warn().Err(err).Str("menu", key.menu).Msg("read a menu kept")
		}
		return nil, time.Time{}, false
	}
	m := newMenu(key)
	if m == nil || proto.Unmarshal(kept.Data, m) != nil {
		return nil, time.Time{}, false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	// A menu kept meanwhile is newer than the one read.
	if newer, ok := c.entries[key]; ok {
		return proto.Clone(newer.menu), newer.refreshed, true
	}
	c.entries[key] = menuEntry{menu: m, refreshed: kept.RefreshedAt}
	return proto.Clone(m), kept.RefreshedAt, true
}

// put keeps a copy of menu for key, given by an agent at now. A menu the agent of the session gave
// again, the same, keeps the time it was refreshed: that agent answers with the menu it read as it
// started, which must not pass for fresh for ever. An agent started aside always refreshes it.
func (c *menuCache) put(ctx context.Context, key menuKey, m proto.Message, now time.Time, aside bool) {
	c.mu.Lock()
	if kept, ok := c.entries[key]; ok && !aside && proto.Equal(kept.menu, m) {
		c.mu.Unlock()
		return
	}
	c.entries[key] = menuEntry{menu: proto.Clone(m), refreshed: now}
	c.mu.Unlock()
	data, err := proto.MarshalOptions{Deterministic: true}.Marshal(m)
	if err == nil {
		err = c.repository.Put(ctx, key.userID, menu.Menu{Key: key.stored(), Data: data, RefreshedAt: now})
	}
	if err != nil {
		c.log.Warn().Err(err).Str("menu", key.menu).Msg("keep a menu")
	}
}

// prune forgets the menus of the user last refreshed before a time, in memory and in the
// repository, and returns how many the repository forgot.
func (c *menuCache) prune(ctx context.Context, userID string, before time.Time) (int64, error) {
	c.mu.Lock()
	for key, entry := range c.entries {
		if key.userID == userID && entry.refreshed.Before(before) {
			delete(c.entries, key)
		}
	}
	c.mu.Unlock()
	n, err := c.repository.Prune(ctx, userID, before)
	if err != nil {
		return 0, fmt.Errorf("prune the menus: %w", err)
	}
	return n, nil
}

// menuSettings digests what of the settings of a session changes the menus of its agent: its
// environment, such as the provider, and the settings of Claude Code, such as its plugins. The
// digest keeps the keys the environment may hold out of the cache.
func menuSettings(settings *hubloov1.SessionSettings) [sha256.Size]byte {
	shaping := &hubloov1.SessionSettings{Env: settings.GetEnv(), ClaudeSettingsJson: settings.GetClaudeSettingsJson()}
	// A map and a string always marshal.
	data, _ := proto.MarshalOptions{Deterministic: true}.Marshal(shaping) //nolint:errcheck // see above
	return sha256.Sum256(data)
}
