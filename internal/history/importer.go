package history

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"sync"
	"time"

	"github.com/rs/zerolog"
)

var (
	// ErrImporterClosed is returned by an importer once closed.
	ErrImporterClosed = errors.New("IMPORTER_CLOSED")
	// ErrConversationEmpty is returned for a conversation without any message yet, which would
	// make a blank session: it is imported once it has one.
	ErrConversationEmpty = errors.New("CONVERSATION_EMPTY")
)

// Imported is what the sink kept of the last import of a conversation, for an importer that
// remembers nothing to read on from there.
type Imported struct {
	// Cursor is the cursor of the last entries stored; nil when none were.
	Cursor Cursor
	// Path, Size and Title are those of the description stored last: the path tells whether the
	// conversation moved since. A sink that keeps no path leaves it empty, and the importer then
	// cannot tell that the conversation moved. Size is that of the last import gone through, which
	// the writes of the next one carry until its last: zero while a replacing import is not through,
	// whose items the sink announces in bulk once it is (Write).
	Path  string
	Size  int64
	Title string
}

// Write is one write of an import into the sink: entries of a conversation, the cursor right
// after them and the description of the conversation, stored together or not at all, so that an
// import resumed from the stored cursor neither skips nor repeats an entry.
type Write struct {
	// Conversation is the description of the conversation.
	Conversation Conversation
	// Replace creates the session of the conversation, or drops the entries and the cursor stored
	// for it before: the first write of an import from the start.
	Replace bool
	// Entries are the entries to add; empty when only the description or the cursor changed.
	Entries []Entry
	// Cursor is the cursor right after the entries.
	Cursor Cursor
	// Last marks the last write of an import: only it describes the session and announces it, so
	// that an import does not announce its session once per batch, with its items reset when the
	// import replaced them. A replacing write that is not the last announces the session it creates
	// or empties too, as every write of a session.
	Last bool
}

// Sink stores what an import brings in; the service implements it. Everything is keyed by the
// user and the identifier of the conversation, the session of the executor: importing again is
// harmless.
//
// Entries arrive file by file, as the source reads them: the conversation, then each of its
// sub-agents. The sink orders them for display by their timestamp or their parent, not by their
// arrival. The last write of an import announces its session. An import that appends to a
// conversation imported in full, as another process writes it, announces in each write the items
// it adds or changes, and a client holding the items adds them. An import that replaces the
// conversation, rewritten, moved or imported for the first time, announces its items in bulk: its
// writes carry a size of zero, and its last write, or that of the import resuming it, announces
// the session with its items reset, and a client holding them reloads them. A write that changes
// the session itself announces it in its unit of work, so that the clients never hold a session
// other than the one stored.
//
// The import owns the session of a conversation until the service relaunches it: the unit of work
// that relaunches an imported session also deletes its import state (ImportRepository.Delete), and
// from then on the sink refuses the conversation with ErrNotImported, as it refuses any
// conversation whose executor session identifier a session of the service already holds, whoever
// owns it: the history of the machine is one for all its users, and the conversation of one never
// arrives in the import of another. A session the import made of a conversation before a session
// of another user claimed it is released: deleted as the user would delete it.
type Sink interface {
	// Write stores a write of an import of a conversation of the user.
	Write(ctx context.Context, userID string, w Write) error
	// Imported returns what was kept of the conversation of the user, and whether it was ever
	// imported.
	Imported(ctx context.Context, userID, id string) (Imported, bool, error)
	// Release deletes the session the import of the user made of the conversation when a session
	// of another user holds it, or held it: the import came between the moment its agent wrote it
	// and the moment the service recorded it, as for a fork. A conversation no other user holds,
	// or of which the import of the user owns no session, is left as it is.
	Release(ctx context.Context, userID, id string) error
}

// Progress is how far an import job went.
type Progress struct {
	// Total is the number of conversations the job goes through; zero until they are listed.
	Total int
	// Done counts the conversations gone through: imported, already up to date, skipped, failed,
	// or deleted by the user, which the import leaves out without counting them anywhere else.
	Done int
	// Imported counts the conversations handed to the sink.
	Imported int
	// Failed counts the conversations that could not be read or stored.
	Failed int
	// Skipped counts the conversations the import leaves alone: those a session of the service
	// holds, which it runs, and those without any message yet.
	Skipped int
}

// Job is an import running in the background.
type Job interface {
	// Progress returns how far the job went.
	Progress() Progress
	// Cancel stops the job after the batch it is importing.
	Cancel()
	// Done is closed when the job ends, finished or cancelled.
	Done() <-chan struct{}
	// Err is why the job ended early, once Done is closed: context.Canceled when cancelled, the
	// error of the listing when the history could not be listed, nil otherwise.
	Err() error
}

// Importer brings the history of a Source into a Sink.
type Importer interface {
	// Start imports every conversation of the source for the user in the background and returns
	// at once. The job outlives ctx, whose values it keeps: only Cancel stops it. While a job of
	// the user runs, Start returns that job.
	Start(ctx context.Context, userID string) Job
	// Import imports one conversation for the user now, when it changed since its last import:
	// only what was written since. Imports of one conversation run one at a time.
	Import(ctx context.Context, userID, id string) error
	// CatchUp imports for the user, as Import does, every conversation written since a time, by
	// the time of its last entry or of its last write, and
	// returns once through them, or with the error of ctx once it is done. The conversations it
	// cannot import are left for later: those without a message, those a session of the service
	// holds or the user deleted quietly, the others with a warning.
	CatchUp(ctx context.Context, userID string, since time.Time) error
	// Close cancels the running jobs and waits for them and for the imports under way to end,
	// until ctx is done; the importer starts nothing afterwards. The service calls it when it
	// stops.
	Close(ctx context.Context) error
}

// imported is what the last import of a conversation saw, to tell whether it changed since and
// where to read from.
type imported struct {
	// complete is unset while an import stopped halfway, or when the state comes from the sink:
	// the conversation is read on from the cursor whatever its size.
	complete bool
	size     int64
	title    string
	// path is the file the cursor points into: a cursor means nothing in another file.
	path   string
	cursor Cursor
}

type memoryImporter struct {
	source Source
	sink   Sink
	log    zerolog.Logger

	mu       sync.Mutex
	closed   bool
	running  sync.WaitGroup
	jobs     map[string]*job
	imported map[string]map[string]imported
	slots    map[string]chan struct{}
}

// NewMemoryImporter returns an Importer that remembers in memory what it imported and where it
// stopped, so it hands the sink only what was written since. What it does not remember, after a
// restart, it asks the sink.
func NewMemoryImporter(source Source, sink Sink, log zerolog.Logger) Importer {
	return &memoryImporter{
		source:   source,
		sink:     sink,
		log:      log,
		jobs:     map[string]*job{},
		imported: map[string]map[string]imported{},
		slots:    map[string]chan struct{}{},
	}
}

func (m *memoryImporter) Start(ctx context.Context, userID string) Job {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed {
		ended := &job{cancel: func() {}, done: make(chan struct{}), err: ErrImporterClosed}
		close(ended.done)
		return ended
	}
	if running, ok := m.jobs[userID]; ok {
		return running
	}
	jobCtx, cancel := context.WithCancel(context.WithoutCancel(ctx))
	j := &job{cancel: cancel, done: make(chan struct{})}
	m.jobs[userID] = j
	m.running.Add(1)
	go m.run(jobCtx, userID, j)
	return j
}

func (m *memoryImporter) run(ctx context.Context, userID string, j *job) {
	defer func() {
		m.mu.Lock()
		delete(m.jobs, userID)
		m.mu.Unlock()
		j.cancel()
		close(j.done)
		m.running.Done()
	}()
	convs, err := m.source.List(ctx)
	if err != nil {
		j.fail(fmt.Errorf("list the conversations: %w", err))
		return
	}
	j.update(func(p *Progress) { p.Total = len(convs) })
	for _, conv := range convs {
		sent, err := m.importConversation(ctx, userID, conv)
		if ctxErr := ctx.Err(); ctxErr != nil {
			j.fail(ctxErr)
			return
		}
		deleted := errors.Is(err, ErrConversationDeleted)
		skipped := !deleted && (errors.Is(err, ErrNotImported) || errors.Is(err, ErrConversationEmpty))
		if err != nil && !deleted && !skipped {
			m.log.Warn().Err(err).Str("conversation", conv.ID).Msg("import a conversation")
		}
		j.update(func(p *Progress) {
			p.Done++
			switch {
			case deleted:
			case skipped:
				p.Skipped++
			case err != nil:
				p.Failed++
			case sent:
				p.Imported++
			}
		})
	}
}

func (m *memoryImporter) Close(ctx context.Context) error {
	m.mu.Lock()
	m.closed = true
	for _, j := range m.jobs {
		j.Cancel()
	}
	m.mu.Unlock()
	ended := make(chan struct{})
	go func() {
		m.running.Wait()
		close(ended)
	}()
	select {
	case <-ended:
		return nil
	case <-ctx.Done():
		return fmt.Errorf("wait for the imports: %w", ctx.Err())
	}
}

func (m *memoryImporter) Import(ctx context.Context, userID, id string) error {
	m.mu.Lock()
	if m.closed {
		m.mu.Unlock()
		return ErrImporterClosed
	}
	m.running.Add(1)
	m.mu.Unlock()
	defer m.running.Done()
	conv, err := m.source.Get(ctx, id)
	if err != nil {
		return fmt.Errorf("import %s: %w", id, err)
	}
	_, err = m.importConversation(ctx, userID, conv)
	return err
}

func (m *memoryImporter) CatchUp(ctx context.Context, userID string, since time.Time) error {
	m.mu.Lock()
	if m.closed {
		m.mu.Unlock()
		return ErrImporterClosed
	}
	m.running.Add(1)
	m.mu.Unlock()
	defer m.running.Done()
	convs, err := m.source.List(ctx)
	if err != nil {
		return fmt.Errorf("list the conversations: %w", err)
	}
	for _, conv := range convs {
		if conv.UpdatedAt.Before(since) && conv.WrittenAt.Before(since) {
			continue
		}
		_, err := m.importConversation(ctx, userID, conv)
		if ctxErr := ctx.Err(); ctxErr != nil {
			return fmt.Errorf("catch up: %w", ctxErr)
		}
		if err != nil && !errors.Is(err, ErrNotImported) && !errors.Is(err, ErrConversationEmpty) {
			m.log.Warn().Err(err).Str("conversation", conv.ID).Msg("catch up on a conversation")
		}
	}
	return nil
}

// slot returns the slot of a conversation of a user, which every import of it holds: two
// imports reading from the same cursor would store the same entries twice. A channel rather than
// a mutex lets a waiting import give up with its context.
func (m *memoryImporter) slot(userID, id string) chan struct{} {
	m.mu.Lock()
	defer m.mu.Unlock()
	key := userID + "\x00" + id
	slot, ok := m.slots[key]
	if !ok {
		slot = make(chan struct{}, 1)
		m.slots[key] = slot
	}
	return slot
}

// last returns what the last import of the conversation saw: from memory, else from the sink.
// What the sink kept is up to date when its size and title are the listed ones: the importer
// stores the real size only once every entry is stored.
func (m *memoryImporter) last(ctx context.Context, userID, id string) (imported, bool, error) {
	m.mu.Lock()
	last, seen := m.imported[userID][id]
	m.mu.Unlock()
	if seen {
		return last, true, nil
	}
	kept, found, err := m.sink.Imported(ctx, userID, id)
	if err != nil {
		return imported{}, false, fmt.Errorf("look up %s: %w", id, err)
	}
	return imported{complete: true, size: kept.Size, title: kept.Title, path: kept.Path, cursor: kept.Cursor}, found, nil
}

// importConversation hands the sink what was written in the conversation since its last import,
// or all of it the first time, and tells whether anything changed. What was imported is looked
// up once the slot is held, so an import that waited reads on from where the other stopped. A
// conversation without any message is left out, and imported in full once it has one.
func (m *memoryImporter) importConversation(ctx context.Context, userID string, conv Conversation) (bool, error) {
	if conv.MessageCount == 0 && !conv.Unreadable {
		return false, fmt.Errorf("import %s: %w", conv.ID, ErrConversationEmpty)
	}
	slot := m.slot(userID, conv.ID)
	select {
	case slot <- struct{}{}:
	case <-ctx.Done():
		return false, fmt.Errorf("wait for the import of %s: %w", conv.ID, ctx.Err())
	}
	defer func() { <-slot }()
	last, seen, err := m.last(ctx, userID, conv.ID)
	if err != nil {
		return false, err
	}
	if seen && last.complete && last.size == conv.Size && last.title == conv.Title && !moved(last, conv) {
		return false, nil
	}
	if seen && moved(last, conv) {
		// Another file now holds the conversation, a twin in another project folder: reading
		// it on from the cursor of the first would mix the two.
		m.log.Info().Str("conversation", conv.ID).Msg("import a conversation moved to another file again")
		seen = false
	}
	if !seen {
		last = imported{}
	}
	cursor, changed, err := m.stream(ctx, userID, conv, last, !seen)
	if seen && errors.Is(err, ErrConversationRewritten) {
		m.log.Info().Str("conversation", conv.ID).Msg("import a rewritten conversation again")
		cursor, changed, err = m.stream(ctx, userID, conv, imported{}, true)
	}
	if err != nil {
		return false, err
	}
	m.remember(userID, conv.ID, imported{complete: true, size: conv.Size, title: conv.Title, path: conv.Path, cursor: cursor})
	return changed, nil
}

// moved tells whether another file holds the conversation than the one last imported from; a
// state without a path cannot tell.
func moved(last imported, conv Conversation) bool {
	return last.path != "" && last.path != conv.Path
}

// stream hands the sink the entries written after the last cursor, from the start replacing what
// it holds when replace is set, and returns where it stopped and whether anything changed. Each
// batch is held until the next one comes, so that the last one is written with the description
// of the conversation and announces the import: one announcement per import. The batches before
// carry the size of the last import, zero for one that replaces, so that an import cut short is
// not taken for a complete one and the sink knows how to announce them; each stored is remembered
// at once, so an import that fails halfway resumes after it rather
// than storing it twice.
func (m *memoryImporter) stream(ctx context.Context, userID string, conv Conversation, last imported, replace bool) (Cursor, bool, error) {
	partial := conv
	partial.Size = last.size
	var held *Batch
	pending := replace
	write := func(w Write) error {
		w.Replace, pending = pending, false
		if err := m.sink.Write(ctx, userID, w); err != nil {
			return fmt.Errorf("store %s: %w", conv.ID, err)
		}
		return nil
	}
	result, err := m.source.Read(ctx, conv, last.cursor, func(batch Batch) error {
		if held != nil {
			if err := write(Write{Conversation: partial, Entries: held.Entries, Cursor: held.Cursor}); err != nil {
				return err
			}
			m.remember(userID, conv.ID, imported{size: last.size, title: last.title, path: conv.Path, cursor: held.Cursor})
		}
		held = &batch
		return nil
	})
	if err != nil {
		return nil, false, fmt.Errorf("read %s: %w", conv.ID, err)
	}
	if !replace && held == nil && last.size == conv.Size && last.title == conv.Title && maps.Equal(last.cursor, result.Cursor) {
		return result.Cursor, false, nil
	}
	final := Write{Conversation: conv, Cursor: result.Cursor, Last: true}
	if held != nil {
		final.Entries = held.Entries
	}
	if err := write(final); err != nil {
		return nil, false, err
	}
	return result.Cursor, true, nil
}

func (m *memoryImporter) remember(userID, id string, seen imported) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.imported[userID] == nil {
		m.imported[userID] = map[string]imported{}
	}
	m.imported[userID][id] = seen
}

type job struct {
	cancel context.CancelFunc
	done   chan struct{}

	mu       sync.Mutex
	progress Progress
	err      error
}

func (j *job) Progress() Progress {
	j.mu.Lock()
	defer j.mu.Unlock()
	return j.progress
}

func (j *job) Cancel() { j.cancel() }

func (j *job) Done() <-chan struct{} { return j.done }

func (j *job) Err() error {
	j.mu.Lock()
	defer j.mu.Unlock()
	return j.err
}

func (j *job) update(change func(*Progress)) {
	j.mu.Lock()
	defer j.mu.Unlock()
	change(&j.progress)
}

func (j *job) fail(err error) {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.err = err
}
