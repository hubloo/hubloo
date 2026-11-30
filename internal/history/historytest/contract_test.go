package historytest_test

import (
	"context"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/history/historytest"
)

// memorySeeder fills a MemorySource and tells a memoryWatcher, standing for an executor.
type memorySeeder struct {
	source  *historytest.MemorySource
	watcher *memoryWatcher

	mu      sync.Mutex
	convs   map[string]history.Conversation
	entries map[string][]history.Entry
}

func newMemorySeeder() *memorySeeder {
	return &memorySeeder{
		source:  historytest.NewMemorySource(),
		watcher: &memoryWatcher{debounce: historytest.Interval / 2, pending: map[string]*time.Timer{}},
		convs:   map[string]history.Conversation{},
		entries: map[string][]history.Entry{},
	}
}

func (s *memorySeeder) Create(t *testing.T, id, cwd string, messages ...historytest.Message) {
	t.Helper()
	now := time.Now()
	s.mu.Lock()
	s.convs[id] = history.Conversation{ID: id, Cwd: cwd, Title: messages[0].Text, StartedAt: now, Path: "memory:" + id}
	s.mu.Unlock()
	s.add(id, messages, history.ChangeCreated)
}

func (s *memorySeeder) Append(t *testing.T, id string, messages ...historytest.Message) {
	t.Helper()
	s.add(id, messages, history.ChangeAppended)
}

func (s *memorySeeder) Rewrite(t *testing.T, id string, messages ...historytest.Message) {
	t.Helper()
	s.mu.Lock()
	s.entries[id] = nil
	s.mu.Unlock()
	s.add(id, messages, history.ChangeAppended)
}

func (s *memorySeeder) AppendSubagent(t *testing.T, id, agentID string, messages ...historytest.Message) {
	t.Helper()
	s.write(id, agentID, messages, history.ChangeAppended)
}

func (s *memorySeeder) add(id string, messages []historytest.Message, kind history.ChangeKind) {
	s.write(id, "", messages, kind)
}

func (s *memorySeeder) write(id, agentID string, messages []historytest.Message, kind history.ChangeKind) {
	s.mu.Lock()
	conv := s.convs[id]
	conv.UpdatedAt = time.Now()
	for _, msg := range messages {
		s.entries[id] = append(s.entries[id], history.Entry{
			Raw:       []byte(fmt.Sprintf("%q", msg.Text)),
			Role:      msg.Role,
			UUID:      fmt.Sprintf("%s-%d", id, len(s.entries[id])),
			Timestamp: conv.UpdatedAt,
			Subagent:  agentID != "",
			AgentID:   agentID,
		})
	}
	s.convs[id] = conv
	entries := append([]history.Entry(nil), s.entries[id]...)
	s.mu.Unlock()
	s.source.Put(conv, entries...)
	s.watcher.written(history.Change{Kind: kind, ConversationID: id, Path: conv.Path})
}

// memoryWatcher reports what a memorySeeder writes, a burst at once.
type memoryWatcher struct {
	debounce time.Duration

	mu      sync.Mutex
	changes chan history.Change
	pending map[string]*time.Timer
	live    map[string]bool
}

func (w *memoryWatcher) Watch(ctx context.Context) (<-chan history.Change, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.changes = make(chan history.Change, 16)
	changes := w.changes
	go func() {
		<-ctx.Done()
		w.mu.Lock()
		defer w.mu.Unlock()
		close(changes)
		w.changes = nil
	}()
	return changes, nil
}

func (w *memoryWatcher) written(change history.Change) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.live == nil {
		w.live = map[string]bool{}
	}
	w.live[change.ConversationID] = true
	if timer, ok := w.pending[change.ConversationID]; ok {
		timer.Reset(w.debounce)
		return
	}
	w.pending[change.ConversationID] = time.AfterFunc(w.debounce, func() {
		w.mu.Lock()
		defer w.mu.Unlock()
		delete(w.pending, change.ConversationID)
		if w.changes != nil {
			w.changes <- change
		}
	})
}

func (w *memoryWatcher) IsLive(_ context.Context, conv history.Conversation) (bool, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if !w.live[conv.ID] {
		return false, history.ErrConversationNotFound
	}
	return true, nil
}

func TestSourceContract(t *testing.T) {
	historytest.SourceContract(t, func(*testing.T) (history.Source, historytest.Seeder) {
		seeder := newMemorySeeder()
		return seeder.source, seeder
	})
}

func TestWatcherContract(t *testing.T) {
	historytest.WatcherContract(t, func(*testing.T) (history.Watcher, historytest.Seeder) {
		seeder := newMemorySeeder()
		return seeder.watcher, seeder
	})
}
