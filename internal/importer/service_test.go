package importer_test

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	eventsqlite "github.com/hubloo/hubloo/internal/event/sqlite"
	"github.com/hubloo/hubloo/internal/executor/claudecode"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/history/historytest"
	historysqlite "github.com/hubloo/hubloo/internal/history/sqlite"
	"github.com/hubloo/hubloo/internal/history/storesink"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/importer"
	importersqlite "github.com/hubloo/hubloo/internal/importer/sqlite"
	inspectormocks "github.com/hubloo/hubloo/internal/inspector/mocks"
	machinemocks "github.com/hubloo/hubloo/internal/machine/mocks"
	"github.com/hubloo/hubloo/internal/session"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

// wait bounds what a test waits for a goroutine of the service: a deadline, never a pace.
const wait = 10 * time.Second

// watcher is a Watcher the test writes the changes of, unbuffered: once the service received a
// change, it is done with the one before.
type watcher struct {
	changes  chan history.Change
	watchErr error

	mu   sync.Mutex
	live map[string]bool
}

func newWatcher() *watcher {
	return &watcher{changes: make(chan history.Change), live: map[string]bool{}}
}

// Watch hands the service the channel the test writes to: the service selects on its own ctx.
func (w *watcher) Watch(context.Context) (<-chan history.Change, error) {
	if w.watchErr != nil {
		return nil, w.watchErr
	}
	return w.changes, nil
}

// IsLive answers by the identifier of the conversation, else by its path.
func (w *watcher) IsLive(_ context.Context, conv history.Conversation) (bool, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	key := conv.ID
	if key == "" {
		key = conv.Path
	}
	live, ok := w.live[key]
	if !ok {
		return false, history.ErrConversationNotFound
	}
	return live, nil
}

func (w *watcher) setLive(id string, live bool) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.live[id] = live
}

// write hands the service a change, and returns once it took it.
func (w *watcher) write(t *testing.T, id string) {
	t.Helper()
	select {
	case w.changes <- history.Change{Kind: history.ChangeAppended, ConversationID: id}:
	case <-time.After(wait):
		require.FailNow(t, "the service took no change")
	}
}

type published struct {
	mu     sync.Mutex
	events []*hubloov1.Event
}

func (p *published) publish(_ string, events []*hubloov1.Event) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.events = append(p.events, events...)
}

func (p *published) all() []*hubloov1.Event {
	p.mu.Lock()
	defer p.mu.Unlock()
	return append([]*hubloov1.Event(nil), p.events...)
}

// liveSink is the sink of the test, which keeps the conversations it would show live as the
// sink of the store does.
type liveSink struct {
	*historytest.RecordingSink
	watcher *watcher
	live    *history.LiveSet
}

func (s liveSink) Write(ctx context.Context, userID string, w history.Write) error {
	if err := s.RecordingSink.Write(ctx, userID, w); err != nil {
		return err //nolint:wrapcheck // the fake of a sink
	}
	if live, err := s.watcher.IsLive(ctx, w.Conversation); w.Last && err == nil && live {
		s.live.Add(history.LiveConversation{UserID: userID, ID: w.Conversation.ID, Path: w.Conversation.Path})
	}
	return nil
}

type fixture struct {
	db        *sql.DB
	lc        *fxtest.Lifecycle
	service   importer.Service
	source    *historytest.MemorySource
	sink      *historytest.RecordingSink
	live      *history.LiveSet
	watcher   *watcher
	settings  importer.SettingsRepository
	imports   history.ImportRepository
	sessions  session.SessionRepository
	store     store.Store
	published *published
	ticks     chan time.Time
	owner     string
	clock     *clock
}

// clock is the clock of the service under test, at now until set.
type clock struct {
	mu sync.Mutex
	at time.Time
}

func (c *clock) now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.at
}

func (c *clock) set(at time.Time) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.at = at
}

type option func(*importer.Deps)

func setUp(t *testing.T, options ...option) *fixture {
	t.Helper()
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	f := &fixture{
		db: db, lc: fxtest.NewLifecycle(t), source: historytest.NewMemorySource(), sink: historytest.NewRecordingSink(),
		watcher: newWatcher(), settings: importersqlite.New(db), sessions: sessionsqlite.New(db),
		imports: historysqlite.New(db),
		store:   storesqlite.New(db, zerolog.Nop()), published: &published{}, ticks: make(chan time.Time), owner: owner.ID,
		clock: &clock{at: now}, live: history.NewLiveSet(),
	}
	imports := history.NewMemoryImporter(f.source, liveSink{RecordingSink: f.sink, watcher: f.watcher, live: f.live}, zerolog.Nop())
	t.Cleanup(func() { _ = imports.Close(context.Background()) })
	deps := importer.Deps{
		Lifecycle: f.lc, Importer: imports, Watcher: f.watcher, Settings: f.settings, Imports: f.imports, Sink: f.sink,
		Store: f.store, Publish: f.published.publish, Live: f.live, DefaultUser: identity.FixedUser(owner.ID), Log: zerolog.Nop(),
	}
	for _, opt := range options {
		opt(&deps)
	}
	f.service = importer.NewServiceWithOptions(deps, importer.Options{
		Every: func(time.Duration) (<-chan time.Time, func()) { return f.ticks, func() {} },
		Now:   f.clock.now,
	})
	return f
}

func (f *fixture) start(t *testing.T) {
	t.Helper()
	f.lc.RequireStart()
	t.Cleanup(f.lc.RequireStop)
}

func (f *fixture) tick(t *testing.T) {
	t.Helper()
	select {
	case f.ticks <- time.Now():
	case <-time.After(wait):
		require.FailNow(t, "the service took no tick")
	}
}

func put(source *historytest.MemorySource, id string) {
	source.Put(history.Conversation{ID: id, Title: id},
		history.Entry{UUID: id + "-1", Role: history.RoleUser, Raw: []byte(`{}`)})
}

func yes() *bool { v := true; return &v }
func no() *bool  { v := false; return &v }

func finished(t *testing.T, f *fixture) importer.JobStatus {
	t.Helper()
	var status importer.JobStatus
	require.Eventually(t, func() bool {
		got, ok := f.service.Progress(f.owner)
		status = got
		return ok && !got.Running
	}, wait, time.Millisecond)
	return status
}

func TestTheNewConversationsAreImportedByDefault(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	f.start(t)

	f.watcher.write(t, "a")
	f.watcher.write(t, "unknown")

	assert.Equal(t, []string{"a"}, f.sink.Imports())
}

func TestTheNewConversationsAreLeftWhenTheUserSaysSo(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	_, err := f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{AutoImport: no()})
	require.NoError(t, err)
	f.start(t)

	f.watcher.write(t, "a")
	f.watcher.write(t, "a")

	assert.Empty(t, f.sink.Imports())
}

func TestAConversationTheServiceRunsIsLeftAloneQuietly(t *testing.T) {
	logs := &lines{}
	f := setUp(t, func(d *importer.Deps) { d.Log = zerolog.New(logs).Level(zerolog.DebugLevel) })
	put(f.source, "a")
	f.source.Put(history.Conversation{ID: "empty"})
	f.sink.Fail("a", history.ErrNotImported)
	f.watcher.setLive("a", true)
	f.start(t)

	f.watcher.write(t, "a")
	f.watcher.write(t, "a")
	f.watcher.write(t, "empty")
	f.watcher.write(t, "empty")
	f.tick(t)
	f.tick(t)

	assert.Empty(t, f.published.all())
	assert.Empty(t, logs.String(), "a conversation left alone is no news")
}

// lines collects what a logger writes.
type lines struct {
	mu  sync.Mutex
	buf strings.Builder
}

func (l *lines) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.buf.Write(p) //nolint:wrapcheck // a strings.Builder never fails
}

func (l *lines) String() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.buf.String()
}

// now is the clock of the service under test.
var now = time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC)

func putAt(source *historytest.MemorySource, id string, at time.Time) {
	source.Put(history.Conversation{ID: id, Title: id, UpdatedAt: at},
		history.Entry{UUID: id + "-1", Role: history.RoleUser, Raw: []byte(`{}`)})
}

func followedAt(t *testing.T, f *fixture) time.Time {
	t.Helper()
	settings, err := f.service.Settings(t.Context(), f.owner)
	require.NoError(t, err)
	return settings.FollowedAt
}

func TestTheConversationsWrittenWhileTheServiceWasStoppedAreCaughtUpAtStart(t *testing.T) {
	f := setUp(t)
	stopped := now.Add(-2 * time.Hour)
	require.NoError(t, f.settings.Put(t.Context(), f.owner, importer.Settings{AutoImport: true, FollowedAt: stopped}))
	putAt(f.source, "before", stopped.Add(-time.Hour))
	putAt(f.source, "while", stopped.Add(time.Hour))

	f.start(t)

	require.Eventually(t, func() bool { return followedAt(t, f).Equal(now) }, wait, time.Millisecond)
	assert.Equal(t, []string{"while"}, f.sink.Imports())
}

func TestNothingIsCaughtUpWhenTheFollowingNeverKnewTheHistory(t *testing.T) {
	f := setUp(t)
	putAt(f.source, "a", now)
	f.start(t)

	f.watcher.write(t, "unknown")

	assert.Empty(t, f.sink.Imports())
	assert.True(t, followedAt(t, f).IsZero(), "nothing is recorded before the stop")
	f.lc.RequireStop()
	assert.Equal(t, now, followedAt(t, f), "the stop records how far the history was followed")
}

func TestTheConversationsWrittenWhileTheFollowingWasOffAreCaughtUpWhenItResumes(t *testing.T) {
	f := setUp(t)
	f.start(t)
	putAt(f.source, "before", now.Add(-time.Hour))

	off, err := f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{AutoImport: no()})
	require.NoError(t, err)
	putAt(f.source, "while", now.Add(time.Hour))
	_, err = f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{AutoImport: yes()})
	require.NoError(t, err)

	assert.Equal(t, now, off.FollowedAt)
	require.Eventually(t, func() bool { return len(f.sink.Imports()) == 1 }, wait, time.Millisecond)
	assert.Equal(t, []string{"while"}, f.sink.Imports())
}

func TestAFailedImportHoldsBackHowFarTheHistoryWasFollowed(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	f.sink.Fail("a", errors.New("disk"))
	f.start(t)
	f.watcher.write(t, "a")
	f.watcher.write(t, "unknown")
	f.clock.set(now.Add(time.Hour))

	off, err := f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{AutoImport: no()})
	require.NoError(t, err)

	assert.Equal(t, now, off.FollowedAt, "the catch-up brings in the change that failed")
}

func TestAnImportThatWentThroughSinceLetsTheRecordAdvance(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	f.sink.Fail("a", errors.New("disk"))
	f.start(t)
	f.watcher.write(t, "a")
	f.watcher.write(t, "unknown")
	f.sink.Fail("a", nil)
	f.clock.set(now.Add(time.Minute))
	f.watcher.write(t, "a")
	f.watcher.write(t, "unknown")
	f.clock.set(now.Add(time.Hour))

	f.lc.RequireStop()

	assert.Equal(t, now.Add(time.Hour), followedAt(t, f))
}

func TestTheStopHoldsTheRecordBackToAnImportItCutsShort(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	f.source.Hold()
	f.lc.RequireStart()
	f.watcher.write(t, "a")
	require.Eventually(t, f.source.Waiting, wait, time.Millisecond)
	f.clock.set(now.Add(time.Hour))

	f.lc.RequireStop()

	assert.Equal(t, now, followedAt(t, f))
}

func TestTheFollowingTurnedOnForTheFirstTimeCatchesUpOnlyTheLastMoments(t *testing.T) {
	f := setUp(t)
	require.NoError(t, f.settings.Put(t.Context(), f.owner, importer.Settings{}))
	f.start(t)
	putAt(f.source, "old", now.Add(-time.Hour))
	putAt(f.source, "recent", now.Add(-time.Second))

	on, err := f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{AutoImport: yes()})
	require.NoError(t, err)

	assert.Equal(t, now, on.FollowedAt)
	require.Eventually(t, func() bool { return len(f.sink.Imports()) == 1 }, wait, time.Millisecond)
	assert.Equal(t, []string{"recent"}, f.sink.Imports())
}

func TestACatchUpCutShortIsDoneAgainInFull(t *testing.T) {
	f := setUp(t)
	stopped := now.Add(-2 * time.Hour)
	require.NoError(t, f.settings.Put(t.Context(), f.owner, importer.Settings{AutoImport: true, FollowedAt: stopped}))
	putAt(f.source, "while", stopped.Add(time.Hour))
	f.source.Hold()
	f.start(t)
	require.Eventually(t, f.source.Waiting, wait, time.Millisecond)

	off, err := f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{AutoImport: no()})
	require.NoError(t, err)

	assert.Equal(t, stopped, off.FollowedAt)
	f.lc.RequireStop()
	assert.Equal(t, stopped, followedAt(t, f), "a following off records nothing at the stop")
	assert.Empty(t, f.sink.Imports())
}

func TestTheStopRecordsNothingWhileACatchUpRuns(t *testing.T) {
	f := setUp(t)
	stopped := now.Add(-2 * time.Hour)
	require.NoError(t, f.settings.Put(t.Context(), f.owner, importer.Settings{AutoImport: true, FollowedAt: stopped}))
	putAt(f.source, "while", stopped.Add(time.Hour))
	f.source.Hold()
	f.lc.RequireStart()
	require.Eventually(t, f.source.Waiting, wait, time.Millisecond)

	f.lc.RequireStop()

	assert.Equal(t, stopped, followedAt(t, f))
}

func TestAFailedCatchUpIsLogged(t *testing.T) {
	logs := &lines{}
	f := setUp(t, func(d *importer.Deps) { d.Log = zerolog.New(logs) })
	stopped := now.Add(-2 * time.Hour)
	require.NoError(t, f.settings.Put(t.Context(), f.owner, importer.Settings{AutoImport: true, FollowedAt: stopped}))
	f.source.FailList(errors.New("no folder"))

	f.start(t)

	require.Eventually(t, func() bool { return strings.Contains(logs.String(), "catch up on the history") }, wait, time.Millisecond)
	assert.Equal(t, stopped, followedAt(t, f))
}

func TestASessionIsShownNoLongerLiveOnceItsConversationStops(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	put(f.source, "b")
	imported := &hubloov1.Session{Kind: "claude_code", Title: "Imported", Archived: true, Imported: true}
	require.NoError(t, f.sessions.Create(t.Context(), f.owner, imported))
	require.NoError(t, f.sessions.SetExecutorSessionID(t.Context(), f.owner, imported.GetId(), "a"))
	f.watcher.setLive("a", true)
	f.watcher.setLive("b", false)
	f.start(t)
	f.watcher.write(t, "a")
	f.watcher.write(t, "b")

	f.tick(t)
	f.tick(t)
	assert.Empty(t, f.published.all())
	f.watcher.setLive("a", false)
	f.tick(t)
	f.tick(t)
	f.tick(t)

	sent := f.published.all()
	require.Len(t, sent, 1)
	assert.Equal(t, imported.GetId(), sent[0].GetSession().GetId())
	assert.False(t, sent[0].GetSession().GetIsLive())
	assert.Equal(t, int64(1), sent[0].GetSeq())
	journal, err := eventsqlite.New(f.db).After(t.Context(), f.owner, 0, 0)
	require.NoError(t, err)
	assert.Len(t, journal, 1)
}

func TestASessionAnnouncedKeepsItsSecretsInTheService(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	imported := &hubloov1.Session{Kind: "claude_code", Imported: true}
	require.NoError(t, f.sessions.Create(t.Context(), f.owner, imported))
	require.NoError(t, f.sessions.SetExecutorSessionID(t.Context(), f.owner, imported.GetId(), "a"))
	f.watcher.setLive("a", true)
	f.start(t)
	f.watcher.write(t, "a")
	// The service takes a tick once it imported the conversation, while it was live.
	f.tick(t)
	// The user takes the session back while the service still watches its conversation: it gets
	// the settings of the app, keys included.
	imported.Settings = &hubloov1.SessionSettings{
		Model:              "opus",
		Env:                map[string]string{"ANTHROPIC_API_KEY": "sk-secret"},
		Credentials:        map[string]string{"github": "ghu_secret"},
		ClaudeSettingsJson: `{"env":{"TOKEN":"secret"}}`,
	}
	require.NoError(t, f.sessions.Update(t.Context(), f.owner, imported))
	f.watcher.setLive("a", false)

	f.tick(t)
	f.tick(t)

	sent := f.published.all()
	require.Len(t, sent, 1)
	journal, err := eventsqlite.New(f.db).After(t.Context(), f.owner, 0, 0)
	require.NoError(t, err)
	require.Len(t, journal, 1)
	for _, e := range []*hubloov1.Event{sent[0], journal[0]} {
		settings := e.GetSession().GetSettings()
		assert.Equal(t, "opus", settings.GetModel())
		assert.Equal(t, map[string]string{"ANTHROPIC_API_KEY": ""}, settings.GetEnv())
		assert.Equal(t, map[string]string{"github": ""}, settings.GetCredentials())
		assert.Empty(t, settings.GetClaudeSettingsJson())
	}
}

func TestASessionGoneOrRunByTheServiceIsNotAnnounced(t *testing.T) {
	f := setUp(t)
	put(f.source, "gone")
	put(f.source, "run")
	run := &hubloov1.Session{Kind: "claude_code"}
	require.NoError(t, f.sessions.Create(t.Context(), f.owner, run))
	require.NoError(t, f.sessions.SetExecutorSessionID(t.Context(), f.owner, run.GetId(), "run"))
	f.watcher.setLive("gone", true)
	f.watcher.setLive("run", true)
	f.start(t)
	f.watcher.write(t, "gone")
	f.watcher.write(t, "run")
	f.tick(t)
	f.watcher.setLive("gone", false)
	f.watcher.setLive("run", false)

	f.tick(t)
	f.tick(t)

	assert.Empty(t, f.published.all())
}

func TestAFailedAnnounceIsLogged(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	imported := &hubloov1.Session{Kind: "claude_code", Imported: true}
	require.NoError(t, f.sessions.Create(t.Context(), f.owner, imported))
	require.NoError(t, f.sessions.SetExecutorSessionID(t.Context(), f.owner, imported.GetId(), "a"))
	f.watcher.setLive("a", true)
	f.start(t)
	f.watcher.write(t, "a")
	_, err := f.db.ExecContext(t.Context(), "CREATE TRIGGER refuse BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT, 'refused'); END")
	require.NoError(t, err)
	f.watcher.setLive("a", false)
	f.tick(t)
	f.tick(t)
	_, err = f.db.ExecContext(t.Context(), "UPDATE sessions SET settings = x'ff'")
	require.NoError(t, err)
	f.watcher.write(t, "a")
	f.watcher.setLive("a", true)
	f.watcher.write(t, "a")
	f.watcher.setLive("a", false)
	f.tick(t)
	f.tick(t)

	assert.Empty(t, f.published.all())
}

func TestAskingForTheExistingConversationsImportsThem(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	put(f.source, "b")
	f.start(t)
	_, ok := f.service.Progress(f.owner)
	require.False(t, ok)

	got, err := f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{ImportExisting: yes()})

	require.NoError(t, err)
	assert.True(t, got.ImportExisting)
	assert.True(t, got.AutoImport)
	status := finished(t, f)
	require.NoError(t, status.Err)
	assert.Equal(t, history.Progress{Total: 2, Done: 2, Imported: 2}, status.Progress)
	require.Eventually(t, func() bool {
		settings, err := f.service.Settings(t.Context(), f.owner)
		return err == nil && !settings.ExistingImportedAt.IsZero()
	}, wait, time.Millisecond)
}

func TestTheImportLeftUnfinishedResumesAtStart(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	require.NoError(t, f.settings.Put(t.Context(), f.owner, importer.Settings{ImportExisting: true}))

	f.start(t)

	require.NoError(t, finished(t, f).Err)
	assert.Equal(t, []string{"a"}, f.sink.Imports())
}

// unrecorded is a SettingsRepository that keeps the first settings put and fails the next ones,
// so that the end of an import is never recorded.
type unrecorded struct {
	importer.SettingsRepository

	mu   sync.Mutex
	puts int
}

func (u *unrecorded) Put(ctx context.Context, userID string, settings importer.Settings) error {
	u.mu.Lock()
	defer u.mu.Unlock()
	u.puts++
	if u.puts > 1 {
		return errors.New("refused")
	}
	return u.SettingsRepository.Put(ctx, userID, settings) //nolint:wrapcheck // the error of the repository
}

func TestAnImportAskedBeforeTheStartIsNotResumedAgain(t *testing.T) {
	f := setUp(t, func(d *importer.Deps) { d.Settings = &unrecorded{SettingsRepository: d.Settings} })
	put(f.source, "a")
	_, err := f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{ImportExisting: yes()})
	require.NoError(t, err)
	require.NoError(t, finished(t, f).Err)

	f.start(t)
	f.watcher.write(t, "unknown")

	status, ok := f.service.Progress(f.owner)
	require.True(t, ok)
	assert.Equal(t, history.Progress{Total: 1, Done: 1, Imported: 1}, status.Progress)
}

func TestAFinishedImportDoesNotResume(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	done := importer.Settings{ImportExisting: true, AutoImport: true, ExistingImportedAt: time.Now()}
	require.NoError(t, f.settings.Put(t.Context(), f.owner, done))
	f.start(t)

	f.watcher.write(t, "unknown")

	_, ok := f.service.Progress(f.owner)
	assert.False(t, ok)
}

func TestNoLongerAskingForTheExistingConversationsCancelsTheirImport(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	f.source.Hold()
	f.start(t)
	_, err := f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{ImportExisting: yes()})
	require.NoError(t, err)
	_, err = f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{ImportExisting: yes()})
	require.NoError(t, err)
	require.Eventually(t, f.source.Waiting, wait, time.Millisecond)
	status, ok := f.service.Progress(f.owner)
	require.True(t, ok)
	assert.True(t, status.Running)

	got, err := f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{ImportExisting: no()})

	require.NoError(t, err)
	assert.False(t, got.ImportExisting)
	require.ErrorIs(t, finished(t, f).Err, context.Canceled)
	settings, err := f.service.Settings(t.Context(), f.owner)
	require.NoError(t, err)
	assert.True(t, settings.ExistingImportedAt.IsZero())
}

func TestAJobEndingAfterTheSettingChangedRecordsNothing(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	gate := f.source.Hold()
	f.start(t)
	_, err := f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{ImportExisting: yes()})
	require.NoError(t, err)
	require.Eventually(t, f.source.Waiting, wait, time.Millisecond)
	require.NoError(t, f.settings.Put(t.Context(), f.owner, importer.DefaultSettings))

	gate <- struct{}{}

	require.NoError(t, finished(t, f).Err)
	settings, err := f.service.Settings(t.Context(), f.owner)
	require.NoError(t, err)
	assert.Equal(t, importer.DefaultSettings, settings)
}

func TestTheStopCancelsTheJobs(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	f.source.Hold()
	f.lc.RequireStart()
	_, err := f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{ImportExisting: yes()})
	require.NoError(t, err)
	require.Eventually(t, f.source.Waiting, wait, time.Millisecond)

	f.lc.RequireStop()

	status, ok := f.service.Progress(f.owner)
	require.True(t, ok)
	require.ErrorIs(t, status.Err, context.Canceled)
	_, err = f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{ImportExisting: yes()})
	require.NoError(t, err)
	status, _ = f.service.Progress(f.owner)
	assert.False(t, status.Running)
}

func TestTheStopGivesUpWhenItsTimeRunsOut(t *testing.T) {
	blocking := &blockingJob{done: make(chan struct{})}
	f := setUp(t, func(d *importer.Deps) { d.Importer = &startOnly{job: blocking} })
	f.lc.RequireStart()
	_, err := f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{ImportExisting: yes()})
	require.NoError(t, err)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	require.ErrorIs(t, f.lc.Stop(ctx), context.Canceled)
	close(blocking.done)
}

// startOnly is an Importer whose jobs are given.
type startOnly struct {
	history.Importer
	job history.Job
}

func (s *startOnly) Start(context.Context, string) history.Job { return s.job }

// blockingJob is a Job that ignores Cancel and ends once done is closed.
type blockingJob struct{ done chan struct{} }

func (j *blockingJob) Progress() history.Progress { return history.Progress{} }
func (j *blockingJob) Cancel()                    {}
func (j *blockingJob) Done() <-chan struct{}      { return j.done }
func (j *blockingJob) Err() error                 { return nil }

func TestAFailingOwnerOrSettingsAreLogged(t *testing.T) {
	f := setUp(t, func(d *importer.Deps) {
		d.DefaultUser = func(context.Context) (string, error) { return "", errors.New("disk") }
	})
	put(f.source, "a")
	f.start(t)

	f.watcher.write(t, "a")
	f.watcher.write(t, "a")

	assert.Empty(t, f.sink.Imports())
}

func TestAFailedImportIsLogged(t *testing.T) {
	f := setUp(t)
	put(f.source, "a")
	f.sink.Fail("a", errors.New("disk"))
	f.start(t)

	f.watcher.write(t, "a")
	f.watcher.write(t, "a")

	assert.Empty(t, f.sink.Imports())
}

func TestAHistoryThatCannotBeWatchedStopsOnlyTheFollowing(t *testing.T) {
	f := setUp(t)
	f.watcher.watchErr = errors.New("no folder")
	f.start(t)

	got, err := f.service.Settings(t.Context(), f.owner)

	require.NoError(t, err)
	assert.Equal(t, importer.DefaultSettings, got)
}

func TestTheSettingsOfABrokenDatabaseFail(t *testing.T) {
	f := setUp(t)
	_, err := f.db.ExecContext(t.Context(), "DROP TABLE machine_user_settings")
	require.NoError(t, err)

	_, err = f.service.Settings(t.Context(), f.owner)
	require.ErrorContains(t, err, "read the settings")
	_, err = f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{})
	require.ErrorContains(t, err, "read the settings")
}

func TestTheSettingsOfAnOwnerTheDatabaseDoesNotKnowCannotBeStored(t *testing.T) {
	const unknown = "usr_01jzzzzzzzzzzzzzzzzzzzzzzz"
	f := setUp(t, func(d *importer.Deps) { d.DefaultUser = identity.FixedUser(unknown) })

	_, err := f.service.UpdateSettings(t.Context(), unknown, importer.SettingsChange{AutoImport: no()})

	require.ErrorContains(t, err, "store the settings")
}

// The history of the terminal is the default user's alone: a person the service serves through
// the network neither changes how it is imported nor gets it, whatever their settings say.
func TestTheHistoryIsImportedForTheDefaultUserAlone(t *testing.T) {
	f := setUp(t)
	other, err := usersqlite.New(f.db).Create(t.Context(), "other")
	require.NoError(t, err)
	theirs := importer.Settings{ImportExisting: true, AutoImport: true, FollowedAt: now.Add(-time.Hour)}
	require.NoError(t, f.settings.Put(t.Context(), other.ID, theirs))
	put(f.source, "a")

	_, err = f.service.Settings(t.Context(), other.ID)
	require.ErrorIs(t, err, importer.ErrNotOwner)
	_, err = f.service.UpdateSettings(t.Context(), other.ID, importer.SettingsChange{ImportExisting: yes(), AutoImport: yes()})
	require.ErrorIs(t, err, importer.ErrNotOwner)
	f.start(t)
	f.watcher.write(t, "a")
	f.watcher.write(t, "a")

	assert.Equal(t, []string{"a"}, f.sink.Imports())
	assert.NotEmpty(t, f.sink.Stored(f.owner, "a"))
	assert.Empty(t, f.sink.Stored(other.ID, "a"))
	_, running := f.service.Progress(other.ID)
	assert.False(t, running)
	kept, err := f.settings.Get(t.Context(), other.ID)
	require.NoError(t, err)
	assert.Equal(t, theirs, kept, "a refused change changes nothing")
}

func TestTheSettingsFailWhenTheOwnerOfTheHistoryCannotBeFound(t *testing.T) {
	f := setUp(t, func(d *importer.Deps) {
		d.DefaultUser = func(context.Context) (string, error) { return "", errors.New("disk") }
	})

	_, err := f.service.Settings(t.Context(), f.owner)
	require.ErrorContains(t, err, "find the owner of the history")
	_, err = f.service.UpdateSettings(t.Context(), f.owner, importer.SettingsChange{AutoImport: no()})
	require.ErrorContains(t, err, "find the owner of the history")
}

func TestMarkLiveShowsTheImportedSessionsStillWritten(t *testing.T) {
	f := setUp(t)
	sessions := map[string]*hubloov1.Session{}
	for _, name := range []string{"live", "quiet", "unknown", "released", "unshown"} {
		s := &hubloov1.Session{Kind: "claude_code", Imported: true}
		require.NoError(t, f.sessions.Create(t.Context(), f.owner, s))
		require.NoError(t, f.imports.Put(t.Context(), f.owner, history.ImportState{SessionID: s.GetId(), Path: "/history/" + name}))
		sessions[name] = s
		if name != "unshown" {
			f.live.Add(history.LiveConversation{UserID: f.owner, ID: name, Path: "/history/" + name, SessionID: s.GetId()})
		}
	}
	require.NoError(t, f.imports.Delete(t.Context(), f.owner, sessions["released"].GetId()))
	run := &hubloov1.Session{Kind: "claude_code", IsLive: true}
	f.watcher.setLive("/history/live", true)
	f.watcher.setLive("/history/quiet", false)
	f.watcher.setLive("/history/released", true)
	f.watcher.setLive("/history/unshown", true)
	sessions["quiet"].IsLive = true
	sessions["released"].IsLive = true
	sessions["unshown"].IsLive = true

	require.NoError(t, f.service.MarkLive(t.Context(), f.owner,
		sessions["live"], sessions["quiet"], sessions["unknown"], sessions["released"], sessions["unshown"], run))

	assert.True(t, sessions["live"].GetIsLive())
	assert.False(t, sessions["quiet"].GetIsLive())
	assert.False(t, sessions["unknown"].GetIsLive())
	assert.False(t, sessions["released"].GetIsLive(), "the service runs a released session")
	assert.False(t, sessions["unshown"].GetIsLive(), "no import showed it live yet")
	assert.True(t, run.GetIsLive(), "a session the service runs is left as it is")
	_, err := f.db.ExecContext(t.Context(), "UPDATE history_imports SET cursor = 'nope'")
	require.NoError(t, err)
	require.ErrorContains(t, f.service.MarkLive(t.Context(), f.owner, sessions["live"]), "find the import")
	require.NoError(t, f.service.MarkLive(t.Context(), f.owner, sessions["unshown"]),
		"a session no import showed live reads nothing")
}

func TestModuleProvidesTheService(t *testing.T) {
	f := setUp(t)
	var (
		service importer.Service
		claims  importer.Claims
	)
	app := fxtest.New(t,
		fx.Supply(zerolog.Nop(), identity.FixedUser(f.owner)),
		fx.Provide(
			func() history.Importer { return history.NewMemoryImporter(f.source, f.sink, zerolog.Nop()) },
			func() history.Watcher { return f.watcher },
			func() importer.SettingsRepository { return f.settings },
			func() history.ImportRepository { return f.imports },
			func() store.Store { return f.store },
			func() history.Publisher { return f.published.publish },
			func() *history.LiveSet { return f.live },
			func() history.Sink { return f.sink },
		),
		importer.Module, fx.Populate(&service, &claims))
	app.RequireStart().RequireStop()

	require.NotNil(t, service)
	assert.Same(t, service, claims)
}

func TestASessionACatchUpShowedLiveIsShownNoLongerLiveOnceItsConversationStops(t *testing.T) {
	source := historytest.NewMemorySource()
	f := setUp(t, func(d *importer.Deps) {
		machines := machinemocks.NewMachineService(t)
		machines.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Id: "mch_1"}, nil).Maybe()
		sink := storesink.New(d.Store, historyTranslator(t), d.Watcher, machines, d.Publish, d.Live,
			inspectormocks.NewInspector(t), zerolog.Nop())
		imports := history.NewMemoryImporter(source, sink, zerolog.Nop())
		t.Cleanup(func() { _ = imports.Close(context.Background()) })
		d.Importer = imports
	})
	stopped := now.Add(-2 * time.Hour)
	require.NoError(t, f.settings.Put(t.Context(), f.owner, importer.Settings{AutoImport: true, FollowedAt: stopped}))
	source.Put(history.Conversation{ID: "while", Title: "while", UpdatedAt: stopped.Add(time.Hour), Path: "/history/while.jsonl"},
		history.Entry{UUID: "while-1", Role: history.RoleUser, Raw: []byte(`{"type":"user","message":{"role":"user","content":"hi"}}`)})
	f.watcher.setLive("while", true)

	f.start(t)
	require.Eventually(t, func() bool { return followedAt(t, f).Equal(now) }, wait, time.Millisecond)
	f.tick(t)
	f.tick(t)
	shown := f.published.all()
	require.NotEmpty(t, shown)
	assert.True(t, shown[len(shown)-1].GetSession().GetIsLive(), "the catch-up shows the session live")

	f.watcher.setLive("while", false)
	f.tick(t)
	f.tick(t)

	sent := f.published.all()
	require.Len(t, sent, len(shown)+1)
	assert.Equal(t, shown[0].GetSession().GetId(), sent[len(sent)-1].GetSession().GetId())
	assert.False(t, sent[len(sent)-1].GetSession().GetIsLive())
	assert.Empty(t, f.live.List())
}

func TestAConversationAnotherUserClaimedIsReleasedForTheDefaultUser(t *testing.T) {
	f := setUp(t)

	f.service.Claimed(t.Context(), "usr_other", "a")
	f.service.Claimed(t.Context(), f.owner, "b")

	assert.Equal(t, []string{f.owner + "/a"}, f.sink.Released(), "the default user's own claims release nothing")
}

func TestAFailedReleaseIsLogged(t *testing.T) {
	logs := &lines{}
	f := setUp(t, func(d *importer.Deps) { d.Log = zerolog.New(logs) })
	f.sink.Fail("a", errors.New("disk"))

	f.service.Claimed(t.Context(), "usr_other", "a")

	assert.Contains(t, logs.String(), "release a conversation another user claimed")
}

func TestNothingIsReleasedWhenTheOwnerOfTheHistoryCannotBeFound(t *testing.T) {
	logs := &lines{}
	f := setUp(t, func(d *importer.Deps) {
		d.Log = zerolog.New(logs)
		d.DefaultUser = func(context.Context) (string, error) { return "", errors.New("disk") }
	})

	f.service.Claimed(t.Context(), "usr_other", "a")

	assert.Empty(t, f.sink.Released())
	assert.Contains(t, logs.String(), "find the owner of the history")
}

// The agent of a fork another user made wrote its conversation, the following of the history made
// a session of it for the default user, and only then did the fork record it: nothing writes the
// conversation again, and the claim alone takes the copy away, however much the import remembers.
func TestTheCopyOfAConversationAnotherUserClaimsAfterItsImportGoesOnTheClaim(t *testing.T) {
	source := historytest.NewMemorySource()
	f := setUp(t, func(d *importer.Deps) {
		machines := machinemocks.NewMachineService(t)
		machines.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Id: "mch_1"}, nil).Maybe()
		insp := inspectormocks.NewInspector(t)
		insp.EXPECT().Unfollow(mock.Anything).Return()
		sink := storesink.New(d.Store, historyTranslator(t), d.Watcher, machines, d.Publish, d.Live,
			insp, zerolog.Nop())
		imports := history.NewMemoryImporter(source, sink, zerolog.Nop())
		t.Cleanup(func() { _ = imports.Close(context.Background()) })
		d.Importer, d.Sink = imports, sink
	})
	other, err := usersqlite.New(f.db).Create(t.Context(), "other")
	require.NoError(t, err)
	source.Put(history.Conversation{ID: "fork", Title: "fork", UpdatedAt: now, Path: "/history/fork.jsonl"},
		history.Entry{UUID: "fork-1", Role: history.RoleUser, Raw: []byte(`{"type":"user","message":{"role":"user","content":"hi"}}`)})
	f.start(t)
	f.watcher.write(t, "fork")
	f.watcher.write(t, "fork")
	copied, err := f.sessions.GetByExecutorSessionID(t.Context(), f.owner, "fork")
	require.NoError(t, err)
	theirs := &hubloov1.Session{Kind: claudecode.Kind}
	require.NoError(t, f.sessions.Create(t.Context(), other.ID, theirs))
	require.NoError(t, f.sessions.SetExecutorSessionID(t.Context(), other.ID, theirs.GetId(), "fork"))

	f.service.Claimed(t.Context(), other.ID, "fork")

	_, err = f.sessions.Get(t.Context(), f.owner, copied.GetId())
	require.ErrorIs(t, err, session.ErrNotFound)
	listed, err := f.sessions.List(t.Context(), f.owner, true)
	require.NoError(t, err)
	assert.Empty(t, listed)
	sent := f.published.all()
	require.NotEmpty(t, sent)
	assert.Equal(t, copied.GetId(), sent[len(sent)-1].GetSession().GetId())
	assert.True(t, sent[len(sent)-1].GetSession().GetDeleted())
}

// historyTranslator translates the history of Claude Code, with no tool of hubloo to hide.
func historyTranslator(t *testing.T) history.EntryTranslator {
	t.Helper()
	registry, err := agenttools.NewRegistryOf()
	require.NoError(t, err)
	return claudecode.NewHistoryTranslator(registry)
}
