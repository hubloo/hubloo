package sessionservice

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"sync"
	"time"

	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// menuTTL is how long the menus of a folder are kept. An agent started to answer them takes
// seconds, while what they list changes only when the user installs or removes something.
const menuTTL = 5 * time.Minute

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

type menuEntry struct {
	menu    proto.Message
	expires time.Time
}

// menuCache keeps the menus agents gave, so that the menus of a session whose agent is idle open
// at once. Its zero value is empty and ready.
type menuCache struct {
	mu      sync.Mutex
	entries map[menuKey]menuEntry
}

// get returns a copy of the menu kept for key, unless there is none or it expired at now.
func (c *menuCache) get(key menuKey, now time.Time) (proto.Message, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	entry, ok := c.entries[key]
	if !ok || !now.Before(entry.expires) {
		return nil, false
	}
	return proto.Clone(entry.menu), true
}

// put keeps a copy of menu for key until menuTTL after now, and forgets the menus expired. The
// same menu given again keeps its expiry: an agent that runs for long answers with the menu it
// read as it started, which must not stay kept for ever.
func (c *menuCache) put(key menuKey, menu proto.Message, now time.Time) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.entries == nil {
		c.entries = map[menuKey]menuEntry{}
	}
	for k, entry := range c.entries {
		if !now.Before(entry.expires) {
			delete(c.entries, k)
		}
	}
	if kept, ok := c.entries[key]; ok && proto.Equal(kept.menu, menu) {
		return
	}
	c.entries[key] = menuEntry{menu: proto.Clone(menu), expires: now.Add(menuTTL)}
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
