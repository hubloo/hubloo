package history

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"sync"

	"github.com/rs/zerolog"
)

// ErrImporterClosed is returned by an importer once closed.
var ErrImporterClosed = errors.New("IMPORTER_CLOSED")

// Imported is what the sink kept of the last import of a conversation, for an importer that
// remembers nothing to read on from there.
type Imported struct {
	// Cursor is the cursor of the last entries stored; nil when none were.
	Cursor Cursor
	// Path, Size and Title are those of the description stored last: the path tells whether the
	// conversation moved since. A sink that keeps no path leaves it empty, and the importer then
	// cannot tell that the conversation moved.
	Path  string
	Size  int64
	Title string
}

// Sink stores what an import brings in; the service implements it. Everything is keyed by the
// user and the identifier of the conversation, the session of the executor: importing again is
// harmless.
//
// Entries arrive file by file, as the source reads them: the conversation, then each of its
// sub-agents. The sink orders them for display by their timestamp or their parent, not by their
// arrival. It announces the entries in bulk rather than one by one: each write that changes the
// entries of a conversation announces its session with its items reset, and a client holding them
// reloads them.
//
// The import owns the session of a conversation until the service relaunches it: the unit of work
// that relaunches an imported session also deletes its import state (ImportRepository.Delete), and
// from then on the sink refuses the conversation with ErrNotImported, as it refuses any
// conversation whose executor session identifier a session of the service already holds.
type Sink interface {
	// ImportConversation creates the conversation for the user, or replaces it and drops the
	// entries and the cursor stored for it before; either way it announces the items reset.
	ImportConversation(ctx context.Context, userID string, conv Conversation) error
	// AppendEntries adds entries to an imported conversation, updates its description, and keeps
	// the cursor right after them, all at once: the entries, the cursor and the description are
	// stored together or not at all, so that an import resumed from the stored cursor neither
	// skips nor repeats an entry. Entries may be empty when only the description or the cursor
	// changed. It announces the items reset when the entries changed them.
	AppendEntries(ctx context.Context, userID string, conv Conversation, entries []Entry, cursor Cursor) error
	// Imported returns what was kept of the conversation of the user, and whether it was ever
	// imported.
	Imported(ctx context.Context, userID, id string) (Imported, bool, error)
}

// Progress is how far an import job went.
type Progress struct {
	// Total is the number of conversations the job goes through; zero until they are listed.
	Total int
	// Done counts the conversations gone through: imported, already up to date, skipped or failed.
	Done int
	// Imported counts the conversations handed to the sink.
	Imported int
	// Failed counts the conversations that could not be read or stored.
	Failed int
	// Skipped counts the conversations a session of the service holds: it runs them, the import
	// leaves them alone.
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
		claimed := errors.Is(err, ErrNotImported)
		switch {
		case claimed:
			m.log.Debug().Str("conversation", conv.ID).Msg("leave a conversation the service runs")
		case err != nil:
			m.log.Warn().Err(err).Str("conversation", conv.ID).Msg("import a conversation")
		}
		j.update(func(p *Progress) {
			p.Done++
			switch {
			case claimed:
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
// up once the slot is held, so an import that waited reads on from where the other stopped.
func (m *memoryImporter) importConversation(ctx context.Context, userID string, conv Conversation) (bool, error) {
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
		if err := m.restart(ctx, userID, conv); err != nil {
			return false, err
		}
		last = imported{}
	}
	cursor, changed, err := m.stream(ctx, userID, conv, last)
	if seen && errors.Is(err, ErrConversationRewritten) {
		m.log.Info().Str("conversation", conv.ID).Msg("import a rewritten conversation again")
		if err := m.restart(ctx, userID, conv); err != nil {
			return false, err
		}
		cursor, _, err = m.stream(ctx, userID, conv, imported{})
		changed = true
	}
	if err != nil {
		return false, err
	}
	m.remember(userID, conv.ID, imported{complete: true, size: conv.Size, title: conv.Title, path: conv.Path, cursor: cursor})
	return changed || !seen, nil
}

// moved tells whether another file holds the conversation than the one last imported from; a
// state without a path cannot tell.
func moved(last imported, conv Conversation) bool {
	return last.path != "" && last.path != conv.Path
}

// restart creates or replaces the conversation in the sink, without entries. Its size is left
// out until its entries are stored, so that an import cut short is not taken for a complete one.
func (m *memoryImporter) restart(ctx context.Context, userID string, conv Conversation) error {
	empty := conv
	empty.Size = 0
	if err := m.sink.ImportConversation(ctx, userID, empty); err != nil {
		return fmt.Errorf("store %s: %w", conv.ID, err)
	}
	return nil
}

// stream appends the entries written after the last cursor, batch by batch, and returns where it
// stopped and whether anything changed. Each stored batch is remembered at once, so an import
// that fails halfway resumes after it rather than storing it twice. The batches carry the size
// of the last import, and the current title so that it stays shown: the sink gets the new size
// with the last cursor, once every entry is stored, whenever anything changed.
func (m *memoryImporter) stream(ctx context.Context, userID string, conv Conversation, last imported) (Cursor, bool, error) {
	partial := conv
	partial.Size = last.size
	sent := false
	result, err := m.source.Read(ctx, conv, last.cursor, func(batch Batch) error {
		if err := m.sink.AppendEntries(ctx, userID, partial, batch.Entries, batch.Cursor); err != nil {
			return fmt.Errorf("store %s: %w", conv.ID, err)
		}
		sent = true
		m.remember(userID, conv.ID, imported{size: last.size, title: last.title, path: conv.Path, cursor: batch.Cursor})
		return nil
	})
	if err != nil {
		return nil, false, fmt.Errorf("read %s: %w", conv.ID, err)
	}
	if !sent && last.size == conv.Size && last.title == conv.Title && maps.Equal(last.cursor, result.Cursor) {
		return result.Cursor, false, nil
	}
	if err := m.sink.AppendEntries(ctx, userID, conv, nil, result.Cursor); err != nil {
		return nil, false, fmt.Errorf("store %s: %w", conv.ID, err)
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
