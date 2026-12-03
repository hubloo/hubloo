// Package historytest holds the contract suites every implementation of the history interfaces
// runs, and the fakes they need.
package historytest

import (
	"context"
	"fmt"
	"maps"
	"slices"
	"sync"

	"github.com/hubloo/hubloo/internal/history"
)

// mainFile is the key of the main file in the cursors of a MemorySource.
const mainFile = ""

// MemorySource is a Source over conversations held in memory; its cursors count entries, those of
// each sub-agent apart.
type MemorySource struct {
	mu        sync.Mutex
	convs     []history.Conversation
	entries   map[string][]history.Entry
	batchSize int
	listErr   error
	readErr   map[string]error
	gate      chan struct{}
	reads     map[string]history.Cursor
	waiting   int
}

// NewMemorySource returns an empty MemorySource handing entries two by two.
func NewMemorySource() *MemorySource {
	return &MemorySource{
		entries:   map[string][]history.Entry{},
		batchSize: 2,
		readErr:   map[string]error{},
		reads:     map[string]history.Cursor{},
	}
}

// Put adds the conversation, or replaces the one with the same identifier, with these entries.
func (s *MemorySource) Put(conv history.Conversation, entries ...history.Entry) {
	s.mu.Lock()
	defer s.mu.Unlock()
	conv.MessageCount = len(entries)
	if conv.Size == 0 {
		conv.Size = int64(len(entries))
	}
	replaced := false
	for i := range s.convs {
		if s.convs[i].ID == conv.ID {
			s.convs[i], replaced = conv, true
		}
	}
	if !replaced {
		s.convs = append(s.convs, conv)
	}
	s.entries[conv.ID] = append([]history.Entry(nil), entries...)
}

// FailList makes List fail with err.
func (s *MemorySource) FailList(err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.listErr = err
}

// FailRead makes Read fail with err for the conversation.
func (s *MemorySource) FailRead(id string, err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.readErr[id] = err
}

// Hold makes each Read wait for a value on the returned channel.
func (s *MemorySource) Hold() chan<- struct{} {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.gate = make(chan struct{})
	return s.gate
}

// Waiting tells whether a Read waits on the channel of Hold.
func (s *MemorySource) Waiting() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.waiting > 0
}

// LastRead returns the cursor the last Read of the conversation started from.
func (s *MemorySource) LastRead(id string) history.Cursor {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.reads[id]
}

// List returns the conversations in the order they were put.
func (s *MemorySource) List(ctx context.Context) ([]history.Conversation, error) {
	if err := ctx.Err(); err != nil {
		return nil, fmt.Errorf("list the conversations: %w", err)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.listErr != nil {
		return nil, s.listErr
	}
	return append([]history.Conversation(nil), s.convs...), nil
}

// Get returns the conversation.
func (s *MemorySource) Get(_ context.Context, id string) (history.Conversation, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, conv := range s.convs {
		if conv.ID == id {
			return conv, nil
		}
	}
	return history.Conversation{}, fmt.Errorf("get %s: %w", id, history.ErrConversationNotFound)
}

// Read hands the entries after from to handle, batchSize at a time.
func (s *MemorySource) Read(ctx context.Context, conv history.Conversation, from history.Cursor, handle func(history.Batch) error) (history.ReadResult, error) {
	s.mu.Lock()
	gate := s.gate
	s.mu.Unlock()
	if gate != nil {
		s.mu.Lock()
		s.waiting++
		s.mu.Unlock()
		defer func() {
			s.mu.Lock()
			s.waiting--
			s.mu.Unlock()
		}()
		select {
		case <-gate:
		case <-ctx.Done():
			return history.ReadResult{}, fmt.Errorf("wait for the gate: %w", ctx.Err())
		}
	}
	id := conv.ID
	s.mu.Lock()
	err := s.readErr[id]
	entries, ok := s.entries[id]
	s.reads[id] = maps.Clone(from)
	s.mu.Unlock()
	if err != nil {
		return history.ReadResult{}, err
	}
	if !ok {
		return history.ReadResult{}, fmt.Errorf("read %s: %w", id, history.ErrConversationNotFound)
	}
	files := map[string][]history.Entry{mainFile: nil}
	for _, entry := range entries {
		files[entry.AgentID] = append(files[entry.AgentID], entry)
	}
	for file, offset := range from {
		if int(offset) > len(files[file]) {
			return history.ReadResult{}, fmt.Errorf("read %s: %w", id, history.ErrConversationRewritten)
		}
	}
	cursor := history.Cursor{}
	for _, file := range slices.Sorted(maps.Keys(files)) {
		run := files[file]
		for i := int(from[file]); i < len(run); i += s.batchSize {
			end := min(i+s.batchSize, len(run))
			cursor[file] = int64(end)
			if err := handle(history.Batch{Entries: run[i:end], Cursor: maps.Clone(cursor)}); err != nil {
				return history.ReadResult{}, err
			}
		}
		cursor[file] = int64(len(run))
	}
	return history.ReadResult{Cursor: cursor}, nil
}

// Call is one write of a RecordingSink.
type Call struct {
	UserID string
	history.Write
}

// RecordingSink is a Sink that records what it is given and keeps the entries of each
// conversation.
type RecordingSink struct {
	mu        sync.Mutex
	calls     []Call
	stored    map[string][]history.Entry
	kept      map[string]history.Imported
	failing   map[string]error
	writes    map[string]int
	failAt    map[string]int
	changed   map[string]bool
	resets    map[string]int
	announced map[string]int
	released  []string
}

// NewRecordingSink returns an empty RecordingSink.
func NewRecordingSink() *RecordingSink {
	return &RecordingSink{
		stored:    map[string][]history.Entry{},
		kept:      map[string]history.Imported{},
		failing:   map[string]error{},
		writes:    map[string]int{},
		failAt:    map[string]int{},
		changed:   map[string]bool{},
		resets:    map[string]int{},
		announced: map[string]int{},
	}
}

// Fail makes every call about the conversation fail with err; a nil err lifts it.
func (s *RecordingSink) Fail(id string, err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.failing[id] = err
}

// FailWrite makes the n-th write of the conversation fail, counting from 1.
func (s *RecordingSink) FailWrite(id string, n int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.failAt[id] = n
}

func key(userID, id string) string { return userID + "/" + id }

// Write records the write and keeps its entries, after dropping those kept before when it
// replaces them. A replacing write announces the session, and the last write of an import
// announces it, with its items reset when a write since the last reset replaced them or stored
// some while the size kept was zero, that of a replacing import not through.
func (s *RecordingSink) Write(_ context.Context, userID string, w history.Write) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	conv := w.Conversation
	if err := s.failing[conv.ID]; err != nil {
		return err
	}
	s.writes[conv.ID]++
	if s.writes[conv.ID] == s.failAt[conv.ID] {
		return fmt.Errorf("write %d to %s refused", s.writes[conv.ID], conv.ID)
	}
	k := key(userID, conv.ID)
	if _, found := s.kept[k]; !found && !w.Replace {
		return fmt.Errorf("write to %s: %w", conv.ID, history.ErrNotImported)
	}
	w.Cursor = maps.Clone(w.Cursor)
	s.calls = append(s.calls, Call{UserID: userID, Write: w})
	if w.Replace {
		s.stored[k] = nil
		s.changed[k] = true
	}
	s.stored[k] = append(s.stored[k], w.Entries...)
	if len(w.Entries) > 0 && s.kept[k].Size == 0 {
		s.changed[k] = true
	}
	s.kept[k] = history.Imported{Cursor: maps.Clone(w.Cursor), Path: conv.Path, Size: conv.Size, Title: conv.Title}
	switch {
	case w.Last:
		s.announced[k]++
		if s.changed[k] {
			s.resets[k]++
		}
		s.changed[k] = false
	case w.Replace:
		s.announced[k]++
	}
	return nil
}

// Imported returns the cursor and the description kept for the conversation of the user.
func (s *RecordingSink) Imported(_ context.Context, userID, id string) (history.Imported, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.failing[id]; err != nil {
		return history.Imported{}, false, err
	}
	kept, ok := s.kept[key(userID, id)]
	kept.Cursor = maps.Clone(kept.Cursor)
	return kept, ok, nil
}

// Release records the release, and leaves what it keeps as it is: it knows no other user.
func (s *RecordingSink) Release(_ context.Context, userID, id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.failing[id]; err != nil {
		return err
	}
	s.released = append(s.released, key(userID, id))
	return nil
}

// Released returns the conversations released, as user/id, in order.
func (s *RecordingSink) Released() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.released...)
}

// Resets counts the times the items of the conversation of the user were announced reset.
func (s *RecordingSink) Resets(userID, id string) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.resets[key(userID, id)]
}

// Announced counts the times the session of the conversation of the user was announced.
func (s *RecordingSink) Announced(userID, id string) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.announced[key(userID, id)]
}

// Calls returns the calls recorded so far.
func (s *RecordingSink) Calls() []Call {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]Call(nil), s.calls...)
}

// Imports returns the identifiers of the conversations imported from the start so far, in order.
func (s *RecordingSink) Imports() []string {
	var ids []string
	for _, call := range s.Calls() {
		if call.Replace {
			ids = append(ids, call.Conversation.ID)
		}
	}
	return ids
}

// Stored returns the UUIDs of the entries kept for the conversation of the user.
func (s *RecordingSink) Stored(userID, id string) []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	uuids := []string{}
	for _, entry := range s.stored[key(userID, id)] {
		uuids = append(uuids, entry.UUID)
	}
	return uuids
}

// LastCursor returns the cursor of the last write to the conversation of the user.
func (s *RecordingSink) LastCursor(userID, id string) history.Cursor {
	calls := s.Calls()
	for i := len(calls) - 1; i >= 0; i-- {
		if calls[i].UserID == userID && calls[i].Conversation.ID == id {
			return calls[i].Cursor
		}
	}
	return nil
}
