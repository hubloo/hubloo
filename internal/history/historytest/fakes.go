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

// Call is one call of a RecordingSink: ImportConversation when Import is set, AppendEntries
// otherwise.
type Call struct {
	Import       bool
	UserID       string
	Conversation history.Conversation
	Entries      []history.Entry
	Cursor       history.Cursor
}

// RecordingSink is a Sink that records what it is given and keeps the entries of each
// conversation.
type RecordingSink struct {
	mu      sync.Mutex
	calls   []Call
	stored  map[string][]history.Entry
	kept    map[string]history.Imported
	failing map[string]error
	appends map[string]int
	failAt  map[string]int
	resets  map[string]int
}

// NewRecordingSink returns an empty RecordingSink.
func NewRecordingSink() *RecordingSink {
	return &RecordingSink{
		stored:  map[string][]history.Entry{},
		kept:    map[string]history.Imported{},
		failing: map[string]error{},
		appends: map[string]int{},
		failAt:  map[string]int{},
		resets:  map[string]int{},
	}
}

// Fail makes every call about the conversation fail with err; a nil err lifts it.
func (s *RecordingSink) Fail(id string, err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.failing[id] = err
}

// FailAppend makes the n-th append to the conversation fail, counting from 1.
func (s *RecordingSink) FailAppend(id string, n int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.failAt[id] = n
}

func key(userID, id string) string { return userID + "/" + id }

// ImportConversation records the call and drops the entries kept for the conversation.
func (s *RecordingSink) ImportConversation(_ context.Context, userID string, conv history.Conversation) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.failing[conv.ID]; err != nil {
		return err
	}
	s.calls = append(s.calls, Call{Import: true, UserID: userID, Conversation: conv})
	s.stored[key(userID, conv.ID)] = nil
	s.resets[key(userID, conv.ID)]++
	s.kept[key(userID, conv.ID)] = history.Imported{Path: conv.Path, Size: conv.Size, Title: conv.Title}
	return nil
}

// AppendEntries records the call and keeps the entries.
func (s *RecordingSink) AppendEntries(_ context.Context, userID string, conv history.Conversation, entries []history.Entry, cursor history.Cursor) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.failing[conv.ID]; err != nil {
		return err
	}
	s.appends[conv.ID]++
	if s.appends[conv.ID] == s.failAt[conv.ID] {
		return fmt.Errorf("append %d to %s refused", s.appends[conv.ID], conv.ID)
	}
	s.calls = append(s.calls, Call{UserID: userID, Conversation: conv, Entries: entries, Cursor: maps.Clone(cursor)})
	s.stored[key(userID, conv.ID)] = append(s.stored[key(userID, conv.ID)], entries...)
	if len(entries) > 0 {
		s.resets[key(userID, conv.ID)]++
	}
	s.kept[key(userID, conv.ID)] = history.Imported{Cursor: maps.Clone(cursor), Path: conv.Path, Size: conv.Size, Title: conv.Title}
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

// Resets counts the times the items of the conversation of the user were announced reset: at each
// import, and at each append that brought entries.
func (s *RecordingSink) Resets(userID, id string) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.resets[key(userID, id)]
}

// Calls returns the calls recorded so far.
func (s *RecordingSink) Calls() []Call {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]Call(nil), s.calls...)
}

// Imports returns the identifiers of the conversations imported so far, in order.
func (s *RecordingSink) Imports() []string {
	var ids []string
	for _, call := range s.Calls() {
		if call.Import {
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

// LastCursor returns the cursor of the last append to the conversation of the user.
func (s *RecordingSink) LastCursor(userID, id string) history.Cursor {
	calls := s.Calls()
	for i := len(calls) - 1; i >= 0; i-- {
		if !calls[i].Import && calls[i].UserID == userID && calls[i].Conversation.ID == id {
			return calls[i].Cursor
		}
	}
	return nil
}
