package storesink_test

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/event"
	eventsqlite "github.com/hubloo/hubloo/internal/event/sqlite"
	"github.com/hubloo/hubloo/internal/executor/claudecode"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	historyclaudecode "github.com/hubloo/hubloo/internal/history/claudecode"
	"github.com/hubloo/hubloo/internal/history/historytest"
	historymocks "github.com/hubloo/hubloo/internal/history/mocks"
	historysqlite "github.com/hubloo/hubloo/internal/history/sqlite"
	"github.com/hubloo/hubloo/internal/history/storesink"
	"github.com/hubloo/hubloo/internal/inspector"
	inspectormocks "github.com/hubloo/hubloo/internal/inspector/mocks"
	"github.com/hubloo/hubloo/internal/item"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/machine"
	machinemocks "github.com/hubloo/hubloo/internal/machine/mocks"
	searchsqlite "github.com/hubloo/hubloo/internal/search/sqlite"
	"github.com/hubloo/hubloo/internal/session"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
)

const owner = "usr_1"

var start = time.Date(2026, 11, 2, 9, 0, 0, 0, time.UTC)

// published records what a sink publishes.
type published struct {
	mu     sync.Mutex
	byUser map[string][]*hubloov1.Event
}

func (p *published) publish(userID string, events []*hubloov1.Event) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.byUser == nil {
		p.byUser = map[string][]*hubloov1.Event{}
	}
	p.byUser[userID] = append(p.byUser[userID], events...)
}

// all returns what was published for the owner.
func (p *published) all() []*hubloov1.Event {
	return p.of(owner)
}

func (p *published) of(userID string) []*hubloov1.Event {
	p.mu.Lock()
	defer p.mu.Unlock()
	return append([]*hubloov1.Event(nil), p.byUser[userID]...)
}

type fixture struct {
	db        *sql.DB
	sink      history.Sink
	sessions  session.SessionRepository
	items     item.ItemRepository
	events    event.EventLog
	imports   history.ImportRepository
	published *published
	live      map[string]bool
	lives     *history.LiveSet
	inspector *unfollowed
}

// unfollowed is an inspector that records the sessions it stops following, and runs then what a
// test asks it to.
type unfollowed struct {
	*inspectormocks.Inspector

	mu       sync.Mutex
	sessions []string
	then     func(sessionID string)
}

func newUnfollowed(t *testing.T) *unfollowed {
	t.Helper()
	u := &unfollowed{Inspector: inspectormocks.NewInspector(t)}
	u.EXPECT().Unfollow(mock.Anything).Run(func(sessionID string) {
		u.mu.Lock()
		u.sessions = append(u.sessions, sessionID)
		then := u.then
		u.mu.Unlock()
		if then != nil {
			then(sessionID)
		}
	}).Return().Maybe()
	return u
}

func (u *unfollowed) all() []string {
	u.mu.Lock()
	defer u.mu.Unlock()
	return append([]string(nil), u.sessions...)
}

// open returns a database with the users usr_1 and usr_2, which the contract uses.
func open(t *testing.T) *sql.DB {
	t.Helper()
	db := sqlitetest.Open(t)
	for _, userID := range []string{"usr_1", "usr_2"} {
		_, err := db.ExecContext(t.Context(), "INSERT INTO users (id, name, created_at) VALUES (?, ?, 0)", userID, userID)
		require.NoError(t, err)
	}
	return db
}

func machines(t *testing.T) machine.MachineService {
	t.Helper()
	m := machinemocks.NewMachineService(t)
	m.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Id: "mch_1"}, nil).Maybe()
	return m
}

func setUp(t *testing.T) *fixture {
	t.Helper()
	db := open(t)
	f := &fixture{
		db: db, sessions: sessionsqlite.New(db), items: itemsqlite.New(db, zerolog.Nop()), events: eventsqlite.New(db),
		imports: historysqlite.New(db), published: &published{}, live: map[string]bool{},
		lives: history.NewLiveSet(), inspector: newUnfollowed(t),
	}
	watcher := historymocks.NewWatcher(t)
	watcher.EXPECT().IsLive(mock.Anything, mock.Anything).RunAndReturn(func(_ context.Context, conv history.Conversation) (bool, error) {
		if conv.ID == "unknown" {
			return false, history.ErrConversationNotFound
		}
		return f.live[conv.ID], nil
	}).Maybe()
	f.sink = storesink.New(storesqlite.New(db, zerolog.Nop()), historyTranslator(t), watcher,
		machines(t), f.published.publish, f.lives, f.inspector, zerolog.Nop())
	return f
}

func TestSinkContract(t *testing.T) {
	historytest.SinkContract(t, func(t *testing.T) historytest.SinkUnderTest {
		f := setUp(t)
		return historytest.SinkUnderTest{Sink: f.sink, Announced: f.announced, Resets: f.resets}
	})
}

// replaced is the write of a whole import of the conversation, without entries.
func replaced(conv history.Conversation) history.Write {
	return history.Write{Conversation: conv, Replace: true, Last: true}
}

// appended is the last write of an import that reads on.
func appended(conv history.Conversation, entries []history.Entry, cursor history.Cursor) history.Write {
	return history.Write{Conversation: conv, Entries: entries, Cursor: cursor, Last: true}
}

func entry(n int, raw string) history.Entry {
	return history.Entry{Raw: []byte(raw), Role: history.RoleUser, UUID: strconv.Itoa(n), Timestamp: start.Add(time.Duration(n) * time.Second)}
}

const (
	prompt   = `{"type":"user","uuid":"u1","message":{"role":"user","content":"Add the shipping fee"}}`
	answer   = `{"type":"assistant","uuid":"a1","message":{"id":"msg_1","content":[{"type":"text","text":"Done."}]}}`
	readCall = `{"type":"assistant","uuid":"a2","message":{"id":"msg_1","content":[{"type":"tool_use","id":"toolu_1","name":"Read","input":{"file_path":"/work/cart.go"}}]}}`
	readDone = `{"type":"user","uuid":"u2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"package cart"}]}}`
)

var conv = history.Conversation{
	ID: "conv-1", Cwd: "/work/shop", Path: "/history/-work-shop/conv-1.jsonl", Title: "Shipping", StartedAt: start, UpdatedAt: start.Add(time.Minute), Size: 100,
}

// announced counts the session events published for the conversation.
func (f *fixture) announced(userID, id string) int {
	ses, err := f.sessions.GetByExecutorSessionID(context.Background(), userID, id)
	if err != nil {
		return 0
	}
	n := 0
	for _, e := range f.published.of(userID) {
		if e.GetSession().GetId() == ses.GetId() {
			n++
		}
	}
	return n
}

// resets counts the session events published with the items of the conversation reset.
func (f *fixture) resets(userID, id string) int {
	ses, err := f.sessions.GetByExecutorSessionID(context.Background(), userID, id)
	if err != nil {
		return 0
	}
	n := 0
	for _, e := range f.published.of(userID) {
		if e.GetItemsReset() && e.GetSession().GetId() == ses.GetId() {
			n++
		}
	}
	return n
}

func (f *fixture) session(t *testing.T, id string) *hubloov1.Session {
	t.Helper()
	got, err := f.sessions.GetByExecutorSessionID(t.Context(), owner, id)
	require.NoError(t, err)
	return got
}

func (f *fixture) itemsOf(t *testing.T, sessionID string) []*hubloov1.Item {
	t.Helper()
	page, _, err := f.items.ListPage(t.Context(), owner, sessionID, 0, 0)
	require.NoError(t, err)
	return page
}

func TestAConversationBecomesAnArchivedSessionOfTheUser(t *testing.T) {
	f := setUp(t)
	f.live[conv.ID] = true

	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv,
		[]history.Entry{entry(1, prompt), entry(2, answer)}, history.Cursor{"": 2})))

	got := f.session(t, conv.ID)
	assert.Equal(t, "mch_1", got.GetMachineId())
	assert.Equal(t, claudecode.Kind, got.GetKind())
	assert.Equal(t, "Shipping", got.GetTitle())
	assert.Equal(t, "/work/shop", got.GetCwd())
	assert.Equal(t, hubloov1.SessionState_SESSION_STATE_DONE, got.GetState())
	assert.True(t, got.GetArchived())
	assert.True(t, got.GetImported())
	assert.False(t, got.GetUnread())
	assert.Equal(t, start, got.GetCreateTime().AsTime())
	items := f.itemsOf(t, got.GetId())
	require.Len(t, items, 2)
	assert.Equal(t, "Add the shipping fee", items[0].GetUserMessage().GetText())
	assert.Equal(t, "Done.", items[1].GetAgentText().GetText())
	assert.Equal(t, start.Add(2*time.Second), items[1].GetCreateTime().AsTime())
}

// kinds tells each event apart: "item", "session" or "reset", a session with its items reset.
func kinds(events []*hubloov1.Event) []string {
	var out []string
	for _, e := range events {
		switch {
		case e.GetItem() != nil:
			out = append(out, "item")
		case e.GetItemsReset():
			out = append(out, "reset")
		default:
			out = append(out, "session")
		}
	}
	return out
}

// sessionEvents keeps the session events.
func sessionEvents(events []*hubloov1.Event) []*hubloov1.Event {
	var out []*hubloov1.Event
	for _, e := range events {
		if e.GetSession() != nil {
			out = append(out, e)
		}
	}
	return out
}

func TestAnAppendJournalsEachItemThenTheSessionAndPublishesThemOnceKept(t *testing.T) {
	f := setUp(t)
	f.live[conv.ID] = true

	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	grown := conv
	grown.Size = 200
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(grown,
		[]history.Entry{entry(1, prompt), entry(2, answer)}, history.Cursor{"": 2})))
	renamed := grown
	renamed.Title, renamed.Size = "Renamed", 250
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(renamed, nil, history.Cursor{"": 2})))

	journal, err := f.events.After(t.Context(), owner, 0, 0)
	require.NoError(t, err)
	sessionID := f.session(t, conv.ID).GetId()
	assert.Equal(t, []string{"reset", "item", "item", "session", "session"}, kinds(journal),
		"the items appended join those the clients hold, nothing to reload")
	stored := f.itemsOf(t, sessionID)
	require.Len(t, stored, 2)
	for i, it := range stored {
		assert.Equal(t, it.GetId(), journal[1+i].GetItem().GetId())
		assert.Equal(t, it.GetPosition(), journal[1+i].GetItem().GetPosition())
		assert.Equal(t, sessionID, journal[1+i].GetItem().GetSessionId())
	}
	assert.Equal(t, "Renamed", journal[4].GetSession().GetTitle())
	sent := f.published.all()
	require.Len(t, sent, 5)
	for i, e := range sent {
		assert.Equal(t, int64(i+1), e.GetSeq())
	}
	for _, e := range sessionEvents(sent) {
		assert.Equal(t, sessionID, e.GetSession().GetId())
		assert.True(t, e.GetSession().GetIsLive())
	}
	assert.False(t, f.session(t, conv.ID).GetIsLive())
	state, err := f.imports.Get(t.Context(), owner, sessionID)
	require.NoError(t, err)
	assert.Equal(t, conv.Path, state.Path)
}

func TestAnAppendJournalsTheCallItCompletes(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(1, readCall)}, history.Cursor{"": 1})))

	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv,
		[]history.Entry{entry(2, readDone), entry(3, answer)}, history.Cursor{"": 3})))

	sent := f.published.all()
	assert.Equal(t, []string{"reset", "item", "session", "item", "item", "session"}, kinds(sent))
	call := sent[3].GetItem()
	assert.Equal(t, sent[1].GetItem().GetId(), call.GetId(), "the call stored before, completed")
	assert.Equal(t, sent[1].GetItem().GetPosition(), call.GetPosition())
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED, call.GetToolCall().GetStatus())
	assert.Equal(t, "Done.", sent[4].GetItem().GetAgentText().GetText())
}

func TestAnAppendOfSeveralWritesJournalsTheItemsOfEach(t *testing.T) {
	f := setUp(t)
	f.live[conv.ID] = true
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	grown := conv
	grown.Size = 300

	require.NoError(t, f.sink.Write(t.Context(), owner, history.Write{
		Conversation: conv, Entries: []history.Entry{entry(1, prompt)}, Cursor: history.Cursor{"": 1},
	}))
	halfway := kinds(f.published.all())
	livesHalfway := f.lives.List()
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(grown, []history.Entry{entry(2, answer)}, history.Cursor{"": 2})))

	assert.Equal(t, []string{"reset", "item"}, halfway, "a write before the last announces its items, not the session")
	assert.Len(t, livesHalfway, 1, "the session is still shown live")
	assert.Equal(t, []string{"reset", "item", "item", "session"}, kinds(f.published.all()))
	assert.Len(t, f.itemsOf(t, f.session(t, conv.ID).GetId()), 2)
}

func TestTheImportThatResumesAReplacingImportCutShortResetsTheItems(t *testing.T) {
	f := setUp(t)
	first := conv
	first.Size = 0
	require.NoError(t, f.sink.Write(t.Context(), owner, history.Write{
		Conversation: first, Replace: true, Entries: []history.Entry{entry(1, prompt)}, Cursor: history.Cursor{"": 1},
	}))
	require.NoError(t, f.sink.Write(t.Context(), owner, history.Write{
		Conversation: first, Entries: []history.Entry{entry(2, answer)}, Cursor: history.Cursor{"": 2},
	}))
	kept, _, err := f.sink.Imported(t.Context(), owner, conv.ID)
	require.NoError(t, err)

	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(3, prompt)}, history.Cursor{"": 3})))
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(4, answer)}, history.Cursor{"": 4})))

	assert.Zero(t, kept.Size, "an import cut short is not taken for a complete one")
	assert.Equal(t, []string{"session", "reset", "item", "session"}, kinds(f.published.all()))
}

// TestAConversationGrowingSeveralFilesAtOnceIsNeverReloaded appends more entries than a batch
// holds, as when the conversation and its sub-agents grow in the same look.
func TestAConversationGrowingSeveralFilesAtOnceIsNeverReloaded(t *testing.T) {
	f := setUp(t)
	source := historytest.NewMemorySource()
	imports := history.NewMemoryImporter(source, f.sink, zerolog.Nop())
	t.Cleanup(func() { _ = imports.Close(context.Background()) })
	lines := []history.Entry{entry(1, prompt), entry(2, answer), entry(3, prompt), entry(4, answer), entry(5, prompt)}
	growing := conv
	growing.Size = 0
	source.Put(growing, lines[:1]...)
	require.NoError(t, imports.Import(t.Context(), owner, conv.ID))
	imported := len(f.published.all())

	source.Put(growing, lines...)
	require.NoError(t, imports.Import(t.Context(), owner, conv.ID))

	assert.Equal(t, []string{"item", "item", "item", "item", "session"}, kinds(f.published.all()[imported:]))
}

// TestAConversationGrowingLineByLineIsNeverReloaded follows a conversation through the importer as
// another process writes it: imported in full, it grows one entry at a time, then is rewritten.
func TestAConversationGrowingLineByLineIsNeverReloaded(t *testing.T) {
	f := setUp(t)
	source := historytest.NewMemorySource()
	imports := history.NewMemoryImporter(source, f.sink, zerolog.Nop())
	t.Cleanup(func() { _ = imports.Close(context.Background()) })
	lines := []history.Entry{entry(1, prompt), entry(2, readCall), entry(3, readDone), entry(4, answer), entry(5, prompt)}
	growing := conv
	growing.Size = 0
	source.Put(growing, lines[:2]...)
	require.NoError(t, imports.Import(t.Context(), owner, conv.ID))
	imported := len(f.published.all())

	for n := 3; n <= len(lines); n++ {
		source.Put(growing, lines[:n]...)
		require.NoError(t, imports.Import(t.Context(), owner, conv.ID))
	}
	grown := f.published.all()[imported:]
	source.Put(growing, lines[:2]...)
	require.NoError(t, imports.Import(t.Context(), owner, conv.ID))
	rewritten := f.published.all()[imported+len(grown):]

	assert.Equal(t, []string{"item", "session", "item", "session", "item", "session"}, kinds(grown),
		"an item event per line appended, the result of a call completing it")
	assert.Equal(t, []string{"reset"}, kinds(rewritten), "a rewrite reloads the items")
	assert.Len(t, f.itemsOf(t, f.session(t, conv.ID).GetId()), 2)
}

func TestASessionShownLiveIsKeptAmongTheLiveOnesUntilShownNoLongerLive(t *testing.T) {
	f := setUp(t)
	f.live[conv.ID] = true

	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	sessionID := f.session(t, conv.ID).GetId()
	shown := history.LiveConversation{UserID: owner, ID: conv.ID, Path: conv.Path, SessionID: sessionID}
	assert.Equal(t, []history.LiveConversation{shown}, f.lives.List())
	assert.Equal(t, map[string]bool{sessionID: true}, f.lives.Sessions(owner))

	f.live[conv.ID] = false
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, nil, history.Cursor{"": 2})))
	assert.Empty(t, f.lives.List())
}

func TestAnImportedSessionChangesWhenItsConversationDid(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, history.Write{
		Conversation: conv, Replace: true, Entries: []history.Entry{entry(1, prompt)}, Cursor: history.Cursor{"": 1}, Last: true,
	}))
	imported := f.session(t, conv.ID).GetUpdateTime().AsTime()
	grown := conv
	grown.Size = 200
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(grown, []history.Entry{entry(300, answer)}, history.Cursor{"": 2})))
	appendedAt := f.session(t, conv.ID).GetUpdateTime().AsTime()
	timeless := grown
	timeless.UpdatedAt, timeless.Title = time.Time{}, "Renamed"
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(timeless, nil, history.Cursor{"": 2})))

	got := f.session(t, conv.ID)
	versions, err := f.sessions.Versions(t.Context(), owner)
	require.NoError(t, err)
	sent := f.published.all()

	assert.Equal(t, conv.UpdatedAt, imported, "the time of the conversation, not of the import")
	assert.Equal(t, start.Add(300*time.Second), appendedAt, "the time of the entries appended")
	assert.Equal(t, appendedAt, got.GetUpdateTime().AsTime(), "a conversation without a time keeps the one it had")
	require.Len(t, versions, 1)
	assert.True(t, versions[0].UpdateTime.Equal(appendedAt), "the fingerprint reads what the events say")
	shown := sessionEvents(sent)
	require.Len(t, shown, 3)
	assert.Equal(t, appendedAt, shown[1].GetSession().GetUpdateTime().AsTime())
}

func TestTheFolderOfAnImportedSessionIsResolvedThroughItsLinks(t *testing.T) {
	f := setUp(t)
	target, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	link := filepath.Join(t.TempDir(), "link")
	require.NoError(t, os.Symlink(target, link))
	linked := conv
	linked.Cwd = link

	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(linked)))
	created := f.session(t, conv.ID).GetCwd()
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(linked, nil, history.Cursor{"": 1})))

	assert.Equal(t, target, created)
	assert.Equal(t, target, f.session(t, conv.ID).GetCwd())
	tmp, err := filepath.EvalSymlinks("/tmp")
	require.NoError(t, err)
	inTmp := conv
	inTmp.ID, inTmp.Cwd = "conv-tmp", "/tmp"
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(inTmp)))
	assert.Equal(t, tmp, f.session(t, "conv-tmp").GetCwd(), "/private/tmp on macOS, as the live sessions name it")
}

func TestAnImportJournalsItsSessionWhenItCreatesItAndOnceDescribed(t *testing.T) {
	f := setUp(t)
	source := historytest.NewMemorySource()
	long := conv
	long.Size = 0
	source.Put(long, entry(1, prompt), entry(2, answer), entry(3, readCall), entry(4, readDone), entry(5, prompt))
	imports := history.NewMemoryImporter(source, f.sink, zerolog.Nop())
	t.Cleanup(func() { _ = imports.Close(context.Background()) })

	require.NoError(t, imports.Import(t.Context(), owner, conv.ID))

	journal, err := f.events.After(t.Context(), owner, 0, 0)
	require.NoError(t, err)
	require.Len(t, journal, 2, "the session created, then described: none per batch")
	assert.False(t, journal[0].GetItemsReset())
	assert.True(t, journal[1].GetItemsReset())
	assert.Len(t, f.itemsOf(t, f.session(t, conv.ID).GetId()), 4)
}

// A replacing write that is not the last of its import still journals the session it creates or
// empties, in its unit of work: the clients and the fingerprint of the sessions agree whatever
// happens to the rest of the import.
func TestAReplacingWriteJournalsTheSessionAsTheFingerprintReadsIt(t *testing.T) {
	f := setUp(t)
	first := conv
	first.Size = 0

	require.NoError(t, f.sink.Write(t.Context(), owner, history.Write{
		Conversation: first, Replace: true, Entries: []history.Entry{entry(1, prompt)}, Cursor: history.Cursor{"": 1},
	}))
	require.NoError(t, f.sink.Write(t.Context(), owner, history.Write{
		Conversation: first, Entries: []history.Entry{entry(2, answer)}, Cursor: history.Cursor{"": 2},
	}))

	journal, err := f.events.After(t.Context(), owner, 0, 0)
	require.NoError(t, err)
	versions, err := f.sessions.Versions(t.Context(), owner)
	require.NoError(t, err)
	require.Len(t, journal, 1)
	require.Len(t, versions, 1)
	shown := journal[0].GetSession()
	assert.Equal(t, versions[0].ID, shown.GetId())
	assert.True(t, versions[0].UpdateTime.Equal(shown.GetUpdateTime().AsTime()))
	assert.False(t, journal[0].GetItemsReset(), "the last write of the import resets the items")
}

func TestACallCompletesInALaterAppend(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(1, readCall)}, history.Cursor{"": 1})))
	sessionID := f.session(t, conv.ID).GetId()
	state, err := f.imports.Get(t.Context(), owner, sessionID)
	require.NoError(t, err)
	require.Contains(t, state.Open, "toolu_1")

	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(2, readDone)}, history.Cursor{"": 2})))

	items := f.itemsOf(t, sessionID)
	require.Len(t, items, 1)
	assert.Equal(t, state.Open["toolu_1"], items[0].GetId())
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED, items[0].GetToolCall().GetStatus())
	assert.Equal(t, "package cart", items[0].GetToolCall().GetOutput())
	state, err = f.imports.Get(t.Context(), owner, sessionID)
	require.NoError(t, err)
	assert.Empty(t, state.Open)
}

func TestTheSearchFindsAnImportedSessionByTheFilesItsAgentRead(t *testing.T) {
	f := setUp(t)
	index := searchsqlite.New(f.db)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv,
		[]history.Entry{entry(1, readCall), entry(2, readDone)}, history.Cursor{"": 2})))

	hits, err := index.Search(t.Context(), owner, "cart.go", 0)

	require.NoError(t, err)
	require.Len(t, hits, 1)
	assert.Equal(t, f.session(t, conv.ID).GetId(), hits[0].GetSession().GetSessionId())

	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	hits, err = index.Search(t.Context(), owner, "cart.go", 0)
	require.NoError(t, err)
	assert.Empty(t, hits, "importing again forgets the files until they are read again")
}

func TestAnOpenCallGoneSinceIsForgotten(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(1, readCall)}, history.Cursor{"": 1})))
	sessionID := f.session(t, conv.ID).GetId()
	require.NoError(t, f.items.Clear(t.Context(), owner, sessionID))

	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(2, readDone)}, history.Cursor{"": 2})))

	assert.Empty(t, f.itemsOf(t, sessionID))
}

func TestImportingAgainEmptiesTheSession(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(1, prompt)}, history.Cursor{"": 1})))
	sessionID := f.session(t, conv.ID).GetId()
	renamed := conv
	renamed.Title, renamed.Cwd = "Rewritten", "/work/elsewhere"

	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(renamed)))

	got := f.session(t, conv.ID)
	assert.Equal(t, sessionID, got.GetId())
	assert.Equal(t, "Rewritten", got.GetTitle())
	assert.Equal(t, "/work/elsewhere", got.GetCwd())
	assert.Empty(t, f.itemsOf(t, sessionID))
}

func TestTheSessionJournaledKeepsItsSecretsInTheService(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	ses := f.session(t, conv.ID)
	ses.Settings = &hubloov1.SessionSettings{
		Model:              "opus",
		Env:                map[string]string{"ANTHROPIC_API_KEY": "sk-secret"},
		Credentials:        map[string]string{"github": "ghu_secret"},
		ClaudeSettingsJson: `{"env":{"TOKEN":"secret"}}`,
	}
	require.NoError(t, f.sessions.Update(t.Context(), owner, ses))

	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(1, prompt)}, history.Cursor{"": 1})))
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))

	journal, err := f.events.After(t.Context(), owner, 0, 0)
	require.NoError(t, err)
	journal = sessionEvents(journal)
	require.Len(t, journal, 3)
	sent := sessionEvents(f.published.all())
	require.Len(t, sent, 3)
	for _, e := range append(journal[1:], sent[1:]...) {
		settings := e.GetSession().GetSettings()
		assert.Equal(t, "opus", settings.GetModel())
		assert.Equal(t, map[string]string{"ANTHROPIC_API_KEY": ""}, settings.GetEnv())
		assert.Equal(t, map[string]string{"github": ""}, settings.GetCredentials())
		assert.Empty(t, settings.GetClaudeSettingsJson())
	}
	assert.Equal(t, "sk-secret", f.session(t, conv.ID).GetSettings().GetEnv()["ANTHROPIC_API_KEY"], "kept by the service")
}

func TestASessionTheImportDoesNotOwnIsLeftAlone(t *testing.T) {
	f := setUp(t)
	run := &hubloov1.Session{Kind: claudecode.Kind, Title: "Run by the service"}
	require.NoError(t, f.sessions.Create(t.Context(), owner, run))
	require.NoError(t, f.sessions.SetExecutorSessionID(t.Context(), owner, run.GetId(), conv.ID))

	_, found, err := f.sink.Imported(t.Context(), owner, conv.ID)
	require.NoError(t, err)
	assert.False(t, found)
	require.ErrorIs(t, f.sink.Write(t.Context(), owner, replaced(conv)), history.ErrNotImported)
	require.ErrorIs(t, f.sink.Write(t.Context(), owner, appended(conv, nil, history.Cursor{"": 1})), history.ErrNotImported)
	require.ErrorIs(t, f.sink.Write(t.Context(), owner, appended(history.Conversation{ID: "never"}, nil, nil)), history.ErrNotImported)

	assert.Equal(t, "Run by the service", f.session(t, conv.ID).GetTitle())
	assert.Empty(t, f.published.all())
}

func TestAReleasedSessionIsNoLongerImported(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	require.NoError(t, f.imports.Delete(t.Context(), owner, f.session(t, conv.ID).GetId()))

	_, found, err := f.sink.Imported(t.Context(), owner, conv.ID)

	require.NoError(t, err)
	assert.False(t, found)
	require.ErrorIs(t, f.sink.Write(t.Context(), owner, replaced(conv)), history.ErrNotImported)
}

func TestADeletedConversationIsNeverImportedAgain(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	_, err := f.sessions.Delete(t.Context(), owner, f.session(t, conv.ID).GetId())
	require.NoError(t, err)
	before := len(f.published.all())

	_, _, err = f.sink.Imported(t.Context(), owner, conv.ID)
	require.ErrorIs(t, err, history.ErrConversationDeleted)
	require.ErrorIs(t, err, history.ErrNotImported)
	for _, w := range []history.Write{replaced(conv), appended(conv, nil, history.Cursor{"": 1})} {
		err := f.sink.Write(t.Context(), owner, w)
		require.ErrorIs(t, err, history.ErrConversationDeleted, "a deleted conversation is counted as such, not skipped")
		require.ErrorIs(t, err, history.ErrNotImported)
	}

	_, err = f.sessions.GetByExecutorSessionID(t.Context(), owner, conv.ID)
	require.ErrorIs(t, err, session.ErrNotFound)
	assert.Len(t, f.published.all(), before)
}

// theirs gives the conversation to a session of usr_2, which runs it.
func (f *fixture) theirs(t *testing.T, id string) *hubloov1.Session {
	t.Helper()
	run := &hubloov1.Session{Kind: claudecode.Kind, Title: "Run by another user"}
	require.NoError(t, f.sessions.Create(t.Context(), "usr_2", run))
	require.NoError(t, f.sessions.SetExecutorSessionID(t.Context(), "usr_2", run.GetId(), id))
	return run
}

func TestAConversationAnotherUserHoldsIsNeverImported(t *testing.T) {
	f := setUp(t)
	run := f.theirs(t, conv.ID)

	_, found, err := f.sink.Imported(t.Context(), owner, conv.ID)
	require.NoError(t, err)
	assert.False(t, found)
	for _, w := range []history.Write{replaced(conv), appended(conv, []history.Entry{entry(1, prompt)}, history.Cursor{"": 1})} {
		err := f.sink.Write(t.Context(), owner, w)
		require.ErrorIs(t, err, history.ErrNotImported)
		require.NotErrorIs(t, err, history.ErrConversationDeleted, "a conversation of another user is skipped")
	}

	_, err = f.sessions.GetByExecutorSessionID(t.Context(), owner, conv.ID)
	require.ErrorIs(t, err, session.ErrNotFound)
	listed, err := f.sessions.List(t.Context(), owner, true)
	require.NoError(t, err)
	assert.Empty(t, listed)
	assert.Empty(t, f.published.all())
	got, err := f.sessions.GetByExecutorSessionID(t.Context(), "usr_2", conv.ID)
	require.NoError(t, err)
	assert.Equal(t, run.GetTitle(), got.GetTitle())
	items, _, err := f.items.ListPage(t.Context(), "usr_2", run.GetId(), 0, 0)
	require.NoError(t, err)
	assert.Empty(t, items, "the session of the other user is left as it is")
}

func TestAConversationAnotherUserDeletedIsNeverImported(t *testing.T) {
	f := setUp(t)
	run := f.theirs(t, conv.ID)
	_, err := f.sessions.Delete(t.Context(), "usr_2", run.GetId())
	require.NoError(t, err)

	_, found, err := f.sink.Imported(t.Context(), owner, conv.ID)
	require.NoError(t, err)
	assert.False(t, found)
	require.ErrorIs(t, f.sink.Write(t.Context(), owner, replaced(conv)), history.ErrNotImported)

	listed, err := f.sessions.List(t.Context(), owner, true)
	require.NoError(t, err)
	assert.Empty(t, listed)
	assert.Empty(t, f.published.all())
}

// The agent of a fork writes its conversation before the fork records it: an import that came
// between made a session of a conversation another user holds, which goes once it is theirs.
func TestTheSessionImportedOfAConversationAnotherUserClaimedSinceIsDeleted(t *testing.T) {
	f := setUp(t)
	f.live[conv.ID] = true
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(1, prompt)}, history.Cursor{"": 1})))
	copied := f.session(t, conv.ID)
	require.NotEmpty(t, f.lives.Sessions(owner))
	f.theirs(t, conv.ID)

	_, found, err := f.sink.Imported(t.Context(), owner, conv.ID)
	require.NoError(t, err)
	assert.False(t, found, "the import reads the conversation again from the start, to replace it")
	before := len(f.published.all())
	err = f.sink.Write(t.Context(), owner, replaced(conv))

	require.ErrorIs(t, err, history.ErrNotImported)
	_, err = f.sessions.Get(t.Context(), owner, copied.GetId())
	require.ErrorIs(t, err, session.ErrNotFound)
	deleted, err := f.sessions.ConversationDeleted(t.Context(), owner, conv.ID)
	require.NoError(t, err)
	assert.True(t, deleted, "no import of the user brings it back")
	sent := f.published.all()[before:]
	require.Len(t, sent, 1)
	assert.True(t, proto.Equal(event.Deleted(copied.GetId()).GetSession(), sent[0].GetSession()), "%v", sent[0])
	assert.NotZero(t, sent[0].GetSeq(), "journaled before it is published")
	journal, err := f.events.After(t.Context(), owner, 0, 0)
	require.NoError(t, err)
	for _, e := range journal {
		assert.True(t, e.GetSession().GetDeleted(), "the journal keeps nothing of the session: %v", e)
	}
	assert.Empty(t, f.lives.Sessions(owner))
	assert.Equal(t, []string{copied.GetId()}, f.inspector.all(), "no state of it is journaled any more")

	require.ErrorIs(t, f.sink.Write(t.Context(), owner, appended(conv, nil, history.Cursor{"": 2})), history.ErrNotImported)
	assert.Len(t, f.published.all(), before+1, "a session released is released once")
}

// Nothing writes the conversation again once the other user claims it: the service releases the
// copy itself.
func TestReleaseDeletesTheCopyOfAConversationAnotherUserClaimed(t *testing.T) {
	f := setUp(t)
	f.live[conv.ID] = true
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(1, prompt)}, history.Cursor{"": 1})))
	copied := f.session(t, conv.ID)
	require.NoError(t, f.sink.Release(t.Context(), owner, conv.ID), "a conversation nobody else holds is left alone")
	f.session(t, conv.ID)
	before := len(f.published.all())
	f.theirs(t, conv.ID)

	require.NoError(t, f.sink.Release(t.Context(), owner, conv.ID))

	_, err := f.sessions.Get(t.Context(), owner, copied.GetId())
	require.ErrorIs(t, err, session.ErrNotFound)
	sent := f.published.all()[before:]
	require.Len(t, sent, 1)
	assert.True(t, sent[0].GetSession().GetDeleted())
	journal, err := f.events.After(t.Context(), owner, 0, 0)
	require.NoError(t, err)
	for _, e := range journal {
		assert.True(t, e.GetSession().GetDeleted(), "the journal keeps nothing of the session: %v", e)
	}
	erased, err := eventsqlite.Payload(event.Deleted(copied.GetId()))
	require.NoError(t, err)
	var named int
	require.NoError(t, f.db.QueryRowContext(t.Context(),
		"SELECT count(*) FROM events WHERE session_id = ? AND payload <> ?", copied.GetId(), erased).Scan(&named))
	assert.Positive(t, named, "the release leaves the events of the session as they were, to the purge")
	assert.Equal(t, []string{copied.GetId()}, f.inspector.all())
	assert.Empty(t, f.lives.Sessions(owner))
	require.NoError(t, f.sink.Release(t.Context(), owner, conv.ID), "released once")
	assert.Len(t, f.published.all(), before+1)
	assert.Len(t, f.inspector.all(), 1)
}

func TestReleaseLeavesASessionTheUserTookBack(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	mine := f.session(t, conv.ID)
	require.NoError(t, f.imports.Delete(t.Context(), owner, mine.GetId()))
	f.theirs(t, conv.ID)

	require.NoError(t, f.sink.Release(t.Context(), owner, conv.ID))

	f.session(t, conv.ID)
	assert.Empty(t, f.inspector.all())
}

func TestASessionGoneWhileItIsReleasedLeavesNothingToRelease(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	f.theirs(t, conv.ID)
	f.inspector.then = func(sessionID string) {
		_, err := f.sessions.Delete(context.Background(), owner, sessionID)
		assert.NoError(t, err)
	}
	before := len(f.published.all())

	require.NoError(t, f.sink.Release(t.Context(), owner, conv.ID))

	assert.Len(t, f.published.all(), before)
}

// Removing a person moves the identifiers of their conversations into the deleted conversations of
// the default user: the import refuses them as conversations the user deleted.
func TestAConversationMovedIntoTheDeletedOnesOfTheUserIsNeverImported(t *testing.T) {
	f := setUp(t)
	_, err := f.db.ExecContext(t.Context(),
		"INSERT INTO deleted_conversations (user_id, executor_session_id, deleted_at) VALUES (?, ?, 0)", owner, conv.ID)
	require.NoError(t, err)

	_, _, err = f.sink.Imported(t.Context(), owner, conv.ID)
	require.ErrorIs(t, err, history.ErrNotImported)
	for _, w := range []history.Write{replaced(conv), appended(conv, nil, history.Cursor{"": 1})} {
		require.ErrorIs(t, f.sink.Write(t.Context(), owner, w), history.ErrConversationDeleted)
	}
	listed, err := f.sessions.List(t.Context(), owner, true)
	require.NoError(t, err)
	assert.Empty(t, listed)
}

func TestTheFailuresOfReleasingASessionAreReturned(t *testing.T) {
	cases := map[string]string{
		"look up the conversations of the other users": "ALTER TABLE deleted_conversations RENAME TO gone",
		"find the import":      "UPDATE history_imports SET cursor = 'nope'",
		"delete the session":   "CREATE TRIGGER refuse BEFORE UPDATE OF deleted ON sessions BEGIN SELECT RAISE(ABORT, 'refused'); END",
		"journal the deletion": "CREATE TRIGGER refuse BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT, 'refused'); END",
	}
	for want, statement := range cases {
		t.Run(want, func(t *testing.T) {
			f := setUp(t)
			require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
			copied := f.session(t, conv.ID)
			f.theirs(t, conv.ID)
			before := len(f.published.all())
			_, err := f.db.ExecContext(t.Context(), statement)
			require.NoError(t, err)

			require.ErrorContains(t, f.sink.Write(t.Context(), owner, replaced(conv)), want)
			require.ErrorContains(t, f.sink.Release(t.Context(), owner, conv.ID), want)
			assert.Len(t, f.published.all(), before)
			if want == "look up the conversations of the other users" {
				_, _, err := f.sink.Imported(t.Context(), owner, conv.ID)
				require.ErrorContains(t, err, want)
				return
			}
			_, err = f.sessions.Get(t.Context(), owner, copied.GetId())
			require.NoError(t, err, "a failed deletion keeps the session")
		})
	}
}

func TestAConversationTheWatcherDoesNotKnowIsNotLive(t *testing.T) {
	f := setUp(t)
	unknown := conv
	unknown.ID = "unknown"

	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(unknown)))

	sent := f.published.all()
	require.Len(t, sent, 1)
	assert.False(t, sent[0].GetSession().GetIsLive())
}

func TestAFailedAppendKeepsNothingAndPublishesNothing(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	before := len(f.published.all())
	_, err := f.db.ExecContext(t.Context(), `CREATE TRIGGER refuse_items BEFORE INSERT ON items
		BEGIN SELECT RAISE(ABORT, 'refused'); END`)
	require.NoError(t, err)

	err = f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(1, prompt)}, history.Cursor{"": 1}))

	require.ErrorContains(t, err, "store an item")
	kept, _, err := f.sink.Imported(t.Context(), owner, conv.ID)
	require.NoError(t, err)
	assert.Empty(t, kept.Cursor)
	assert.Len(t, f.published.all(), before)
}

func TestTheFailuresOfTheStoreAreReturned(t *testing.T) {
	cases := map[string]string{
		"keep the import":      "CREATE TRIGGER refuse BEFORE UPDATE ON history_imports BEGIN SELECT RAISE(ABORT, 'refused'); END",
		"describe the session": "CREATE TRIGGER refuse BEFORE UPDATE ON sessions BEGIN SELECT RAISE(ABORT, 'refused'); END",
		"journal an item":      "CREATE TRIGGER refuse BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT, 'refused'); END",
		// The import journaled one event, the append its item: the next is the session.
		"journal the session": "CREATE TRIGGER refuse BEFORE INSERT ON events WHEN (SELECT COUNT(*) FROM events) >= 2 BEGIN SELECT RAISE(ABORT, 'refused'); END",
	}
	for want, trigger := range cases {
		t.Run(want, func(t *testing.T) {
			f := setUp(t)
			require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
			_, err := f.db.ExecContext(t.Context(), trigger)
			require.NoError(t, err)

			err = f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(1, prompt)}, history.Cursor{"": 1}))

			require.ErrorContains(t, err, want)
		})
	}
}

func TestTheFailuresOfAnImportAreReturned(t *testing.T) {
	cases := map[string]string{
		"create the session":  "CREATE TRIGGER refuse BEFORE INSERT ON sessions BEGIN SELECT RAISE(ABORT, 'refused'); END",
		"keep the import":     "CREATE TRIGGER refuse BEFORE INSERT ON history_imports BEGIN SELECT RAISE(ABORT, 'refused'); END",
		"journal the session": "CREATE TRIGGER refuse BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT, 'refused'); END",
		"key the session":     "CREATE TRIGGER refuse BEFORE UPDATE OF executor_session_id ON sessions BEGIN SELECT RAISE(ABORT, 'refused'); END",
	}
	for want, trigger := range cases {
		t.Run(want, func(t *testing.T) {
			f := setUp(t)
			_, err := f.db.ExecContext(t.Context(), trigger)
			require.NoError(t, err)

			require.ErrorContains(t, f.sink.Write(t.Context(), owner, replaced(conv)), want)
		})
	}
}

func TestReimportingFailsWhenTheSessionCannotBeEmptied(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	_, err := f.db.ExecContext(t.Context(), "CREATE TRIGGER refuse BEFORE UPDATE OF items_from ON sessions BEGIN SELECT RAISE(ABORT, 'refused'); END")
	require.NoError(t, err)
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(1, prompt)}, history.Cursor{"": 1})))

	require.ErrorContains(t, f.sink.Write(t.Context(), owner, replaced(conv)), "clear the session")
}

func TestTheReadsOfABrokenDatabaseFail(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.sink.Write(t.Context(), owner, replaced(conv)))
	require.NoError(t, f.sink.Write(t.Context(), owner, appended(conv, []history.Entry{entry(1, readCall)}, history.Cursor{"": 1})))
	_, err := f.db.ExecContext(t.Context(), "UPDATE items SET content = x'ff'")
	require.NoError(t, err)

	require.ErrorContains(t, f.sink.Write(t.Context(), owner, appended(conv, nil, history.Cursor{"": 2})), "read an open call")

	_, err = f.db.ExecContext(t.Context(), "UPDATE history_imports SET cursor = 'nope'")
	require.NoError(t, err)
	_, _, err = f.sink.Imported(t.Context(), owner, conv.ID)
	require.ErrorContains(t, err, "find the import")
	require.ErrorContains(t, f.sink.Write(t.Context(), owner, replaced(conv)), "find the import")

	_, err = f.db.ExecContext(t.Context(), "UPDATE sessions SET settings = x'ff'")
	require.NoError(t, err)
	_, _, err = f.sink.Imported(t.Context(), owner, conv.ID)
	require.ErrorContains(t, err, "find the session")
	require.ErrorContains(t, f.sink.Write(t.Context(), owner, replaced(conv)), "find the session")
}

func TestTheMachineIsReadOnce(t *testing.T) {
	db := open(t)
	m := machinemocks.NewMachineService(t)
	m.EXPECT().Get(mock.Anything).Return(nil, errors.New("disk")).Once()
	m.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Id: "mch_1"}, nil).Once()
	watcher := historymocks.NewWatcher(t)
	watcher.EXPECT().IsLive(mock.Anything, mock.Anything).Return(false, nil).Maybe()
	sink := storesink.New(storesqlite.New(db, zerolog.Nop()), historyTranslator(t), watcher, m,
		func(string, []*hubloov1.Event) {}, history.NewLiveSet(), inspectormocks.NewInspector(t), zerolog.Nop())

	require.ErrorContains(t, sink.Write(t.Context(), owner, replaced(conv)), "read the machine")
	require.NoError(t, sink.Write(t.Context(), owner, replaced(conv)))
	other := conv
	other.ID = "conv-2"
	require.NoError(t, sink.Write(t.Context(), owner, replaced(other)))
}

func TestModuleProvidesTheSink(t *testing.T) {
	var sink history.Sink
	watcher := historymocks.NewWatcher(t)
	registry, err := agenttools.NewRegistryOf()
	require.NoError(t, err)
	app := fxtest.New(t,
		fx.Supply(zerolog.Nop()),
		fx.Provide(
			func() store.Store { return storesqlite.New(open(t), zerolog.Nop()) },
			func() agenttools.Registry { return registry },
			claudecode.NewHistoryTranslator,
			func() history.Watcher { return watcher },
			func() machine.MachineService { return machines(t) },
			func() history.Publisher { return func(string, []*hubloov1.Event) {} },
			history.NewLiveSet,
			func() inspector.Inspector { return inspectormocks.NewInspector(t) },
		),
		storesink.Module, fx.Populate(&sink))
	app.RequireStart().RequireStop()

	require.NotNil(t, sink)
}

// writeConversation writes a conversation of one prompt in the history of dir.
func writeConversation(t *testing.T, dir, id string) {
	t.Helper()
	project := filepath.Join(dir, "-work-shop")
	require.NoError(t, os.MkdirAll(project, 0o700))
	line := `{"type":"user","uuid":"u1","cwd":"/work/shop","timestamp":"2026-11-02T09:00:00Z","message":{"role":"user","content":"Hello"}}` + "\n"
	require.NoError(t, os.WriteFile(filepath.Join(project, id+".jsonl"), []byte(line), 0o600))
}

// created waits for the watcher to report the conversation created.
func created(t *testing.T, changes <-chan history.Change, id string) {
	t.Helper()
	deadline := time.After(10 * time.Second)
	for {
		select {
		case change := <-changes:
			if change.ConversationID == id && change.Kind == history.ChangeCreated {
				return
			}
		case <-deadline:
			require.FailNow(t, "the conversation was never reported", id)
		}
	}
}

// The service records the executor session identifier of a session it starts before the agent
// writes the first line of its conversation: the import that follows the watcher then leaves the
// conversation to the service, and claims only the conversations no session holds.
func TestAConversationTheServiceRecordedFirstIsNeverClaimed(t *testing.T) {
	f := setUp(t)
	dir := t.TempDir()
	opts := historyclaudecode.Options{Dir: dir, Interval: 10 * time.Millisecond, IdleInterval: 10 * time.Millisecond}
	watcher := historyclaudecode.NewWatcherWithOptions(opts, zerolog.Nop())
	imports := history.NewMemoryImporter(historyclaudecode.NewSourceWithOptions(opts, zerolog.Nop()), f.sink, zerolog.Nop())
	t.Cleanup(func() { _ = imports.Close(context.Background()) })
	changes, err := watcher.Watch(t.Context())
	require.NoError(t, err)
	run := &hubloov1.Session{Kind: claudecode.Kind, Title: "Run by the service"}
	require.NoError(t, f.sessions.Create(t.Context(), owner, run))
	require.NoError(t, f.sessions.SetExecutorSessionID(t.Context(), owner, run.GetId(), "run-1"))

	writeConversation(t, dir, "run-1")
	created(t, changes, "run-1")
	writeConversation(t, dir, "terminal-1")
	created(t, changes, "terminal-1")

	require.ErrorIs(t, imports.Import(t.Context(), owner, "run-1"), history.ErrNotImported)
	require.NoError(t, imports.Import(t.Context(), owner, "terminal-1"))
	got := f.session(t, "run-1")
	assert.Equal(t, run.GetId(), got.GetId())
	assert.False(t, got.GetImported())
	assert.Empty(t, f.itemsOf(t, run.GetId()))
	assert.True(t, f.session(t, "terminal-1").GetImported())
}

// A rewind to the first message starts the agent of a session in a new conversation: the one it
// gave up stays the service's, and the import never makes a session of it.
func TestAConversationTheServiceGaveUpIsNeverClaimed(t *testing.T) {
	f := setUp(t)
	dir := t.TempDir()
	opts := historyclaudecode.Options{Dir: dir, Interval: 10 * time.Millisecond, IdleInterval: 10 * time.Millisecond}
	watcher := historyclaudecode.NewWatcherWithOptions(opts, zerolog.Nop())
	imports := history.NewMemoryImporter(historyclaudecode.NewSourceWithOptions(opts, zerolog.Nop()), f.sink, zerolog.Nop())
	t.Cleanup(func() { _ = imports.Close(context.Background()) })
	changes, err := watcher.Watch(t.Context())
	require.NoError(t, err)
	run := &hubloov1.Session{Kind: claudecode.Kind, Title: "Run by the service"}
	require.NoError(t, f.sessions.Create(t.Context(), owner, run))
	require.NoError(t, f.sessions.SetExecutorSessionID(t.Context(), owner, run.GetId(), "run-1"))
	writeConversation(t, dir, "run-1")
	created(t, changes, "run-1")

	require.NoError(t, f.sessions.SetExecutorSessionID(t.Context(), owner, run.GetId(), "run-2"))

	require.ErrorIs(t, imports.Import(t.Context(), owner, "run-1"), history.ErrNotImported)
	listed, err := f.sessions.List(t.Context(), owner, true)
	require.NoError(t, err)
	require.Len(t, listed, 1, "no session is made of the conversation given up")
	assert.Equal(t, run.GetId(), listed[0].GetId())
	assert.Empty(t, f.itemsOf(t, run.GetId()))
}

// Another user runs a session from the service, whose agent writes its conversation in the history
// of the machine: no path of the import of the default user makes a session of it, the following
// of the history, its catch-up or the import of the existing conversations.
func TestAConversationAnotherUserRunsIsLeftAloneByEveryImport(t *testing.T) {
	f := setUp(t)
	dir := t.TempDir()
	opts := historyclaudecode.Options{Dir: dir, Interval: 10 * time.Millisecond, IdleInterval: 10 * time.Millisecond}
	watcher := historyclaudecode.NewWatcherWithOptions(opts, zerolog.Nop())
	imports := history.NewMemoryImporter(historyclaudecode.NewSourceWithOptions(opts, zerolog.Nop()), f.sink, zerolog.Nop())
	t.Cleanup(func() { _ = imports.Close(context.Background()) })
	changes, err := watcher.Watch(t.Context())
	require.NoError(t, err)
	f.theirs(t, "run-1")

	writeConversation(t, dir, "run-1")
	created(t, changes, "run-1")

	require.ErrorIs(t, imports.Import(t.Context(), owner, "run-1"), history.ErrNotImported)
	require.NoError(t, imports.CatchUp(t.Context(), owner, time.Time{}))
	job := imports.Start(t.Context(), owner)
	<-job.Done()
	require.NoError(t, job.Err())
	assert.Equal(t, history.Progress{Total: 1, Done: 1, Skipped: 1}, job.Progress())
	listed, err := f.sessions.List(t.Context(), owner, true)
	require.NoError(t, err)
	assert.Empty(t, listed)
	assert.Empty(t, f.published.all())
}

// historyTranslator translates the history of Claude Code, with no tool of hubloo to hide.
func historyTranslator(t *testing.T) history.EntryTranslator {
	t.Helper()
	registry, err := agenttools.NewRegistryOf()
	require.NoError(t, err)
	return claudecode.NewHistoryTranslator(registry)
}
