package sessionservice

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/bus/memory"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	importermocks "github.com/hubloo/hubloo/internal/importer/mocks"
	inspectormocks "github.com/hubloo/hubloo/internal/inspector/mocks"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/menu"
	menusqlite "github.com/hubloo/hubloo/internal/menu/sqlite"
	"github.com/hubloo/hubloo/internal/project"
	serverkeymocks "github.com/hubloo/hubloo/internal/serverkey/mocks"
	"github.com/hubloo/hubloo/internal/session"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/internal/worksite"
	worksitefolder "github.com/hubloo/hubloo/internal/worksite/folder"
	kittext "github.com/hubloo/hubloo/pkg/kit/text"
)

type oneMachine struct{}

func (oneMachine) Get(context.Context) (*hubloov1.Machine, error) {
	return &hubloov1.Machine{Id: "mch_1"}, nil
}

func (oneMachine) Prove(context.Context, []byte) ([]byte, error) { return nil, nil }

// quietHistory is a history nobody writes in.
type quietHistory struct{}

func (quietHistory) Watch(context.Context) (<-chan history.Change, error) { return nil, nil }

func (quietHistory) IsLive(context.Context, history.Conversation) (bool, error) { return false, nil }

// idleTracker follows nothing.
type idleTracker struct{}

func (idleTracker) Track(context.Context, string, string, string) error { return nil }
func (idleTracker) Untrack(string, string)                              {}
func (idleTracker) Poke(string, string)                                 {}
func (idleTracker) Observe(string, string, string) project.Reaction     { return project.Reaction{} }
func (idleTracker) State(string, string) (*hubloov1.GitState, bool)     { return nil, false }
func (idleTracker) Subscribe(func(project.Update)) func()               { return func() {} }
func (idleTracker) Close() error                                        { return nil }

// newService returns the service over a database of its own, without executors, its database and
// its user.
func newService(t *testing.T) (*service, *sql.DB, string) {
	t.Helper()
	db := sqlitetest.Open(t)
	users := usersqlite.New(db)
	owner, err := users.EnsureDefault(t.Context())
	require.NoError(t, err)
	insp := inspectormocks.NewInspector(t)
	insp.EXPECT().OnMerged(mock.Anything).Return()
	insp.EXPECT().OnDiscard(mock.Anything).Return()
	insp.EXPECT().Follow(mock.Anything, mock.Anything, mock.Anything).Return(nil).Maybe()
	insp.EXPECT().Unfollow(mock.Anything).Return().Maybe()
	insp.EXPECT().Apply(mock.Anything, mock.Anything, mock.Anything, mock.Anything).Return().Maybe()
	svc := NewSessionService(storesqlite.New(db, zerolog.Nop()), memory.New(memory.Buffer), sessionsqlite.New(db), itemsqlite.New(db, zerolog.Nop()),
		users, executor.NewRegistry(nil), oneMachine{}, serverkeymocks.NewOpener(t), quietHistory{}, insp, idleTracker{}, NewCompletions(),
		card.NewWaits(), menusqlite.New(db), importermocks.NewClaims(t), worksite.NewSites(worksitefolder.New(), nil), nil, nil, zerolog.Nop())
	s, ok := svc.(*service)
	require.True(t, ok)
	t.Cleanup(func() { _ = s.Shutdown(context.Background()) })
	return s, db, owner.ID
}

func TestAStopWhileARunEndsKeepsItFromStartingAgain(t *testing.T) {
	s, db, owner := newService(t)
	sess := &hubloov1.Session{Kind: DefaultKind, State: hubloov1.SessionState_SESSION_STATE_INTERRUPTED}
	require.NoError(t, sessionsqlite.New(db).Create(t.Context(), owner, sess))
	s.exiting[sess.GetId()] = true

	require.NoError(t, s.stopRun(t.Context(), sess.GetId()))
	require.NoError(t, s.stopRun(t.Context(), "ses_idle"))
	assert.True(t, s.stopped[sess.GetId()], "the stop of a run that is ending is remembered")
	assert.False(t, s.stopped["ses_idle"], "the stop of a session without a run is not")
	s.resume(t.Context(), owner, sess.GetId(), hubloov1.NoticeKind_NOTICE_KIND_RESUMED_AFTER_CRASH, true)

	got, err := s.Get(t.Context(), owner, sess.GetId())
	require.NoError(t, err)
	assert.Equal(t, hubloov1.SessionState_SESSION_STATE_WAITING, got.GetState(), "left waiting, not started again")
	assert.Empty(t, s.stopped)
	assert.Empty(t, s.runs)
}

func TestTheCommandsArePrunedEveryDay(t *testing.T) {
	s, db, owner := newService(t)
	ticks := make(chan time.Time)
	stopped := make(chan struct{})
	s.every = func(d time.Duration) (<-chan time.Time, func()) {
		assert.Equal(t, PruneInterval, d)
		return ticks, func() { close(stopped) }
	}
	require.NoError(t, s.Resume(t.Context()))
	require.NoError(t, s.journal.store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
		_, _, err := tx.Commands().Record(ctx, owner, "ses_1", "cmd_1", "")
		return err //nolint:wrapcheck // the test checks it
	}))
	_, err := db.ExecContext(t.Context(), "UPDATE commands SET created_at = 0")
	require.NoError(t, err)
	menus := menusqlite.New(db)
	require.NoError(t, menus.Put(t.Context(), owner, menu.Menu{Key: "old", RefreshedAt: time.Now().Add(-MenuRetention - time.Hour)}))
	require.NoError(t, menus.Put(t.Context(), owner, menu.Menu{Key: "recent", RefreshedAt: time.Now()}))

	ticks <- time.Now()

	require.Eventually(t, func() bool {
		var n int
		require.NoError(t, db.QueryRowContext(t.Context(), "SELECT count(*) FROM commands").Scan(&n))
		return n == 0
	}, 5*time.Second, time.Millisecond)
	require.Eventually(t, func() bool {
		_, err := menus.Get(t.Context(), owner, "old")
		return errors.Is(err, menu.ErrNotFound)
	}, 5*time.Second, time.Millisecond, "the menus not refreshed for long are pruned")
	_, err = menus.Get(t.Context(), owner, "recent")
	require.NoError(t, err)
	require.NoError(t, s.Shutdown(t.Context()))
	<-stopped
}

func TestARewindNobodyWaitsForLeavesNothingBehind(t *testing.T) {
	lr := &liveRun{rewinding: map[string]chan rewindOutcome{}}

	_, forget := lr.awaitRewind("msg_1")
	again, forgetAgain := lr.awaitRewind("msg_2")
	forget()
	forget()

	assert.Len(t, lr.rewinding, 1, "a refused rewind forgets its wait")
	forgetAgain()
	assert.Empty(t, lr.rewinding)
	assert.Empty(t, again, "no outcome for a rewind forgotten")
}

func TestFallbackTitle(t *testing.T) {
	long := "Refactor the authentication middleware so that every route checks the token"
	cases := map[string]string{
		"":                                "",
		"Fix the login":                   "Fix the login",
		"\n \n  Fix\tthe   login  \nmore": "Fix the login",
		long:                              "Refactor the authentication middleware so that every route…",
		strings.Repeat("é", 70):           strings.Repeat("é", 59) + "…",
		strings.Repeat("\U0001F468\u200D\U0001F469\u200D\U0001F467\u200D\U0001F466", 70): strings.Repeat("\U0001F468\u200D\U0001F469\u200D\U0001F467\u200D\U0001F466", 59) + "…",
		"Pourquoi ça plante, vraiment, dans ce module de synchronisation ?":              "Pourquoi ça plante, vraiment, dans ce module de…",
	}
	for text, want := range cases {
		got := fallbackTitle(text)
		assert.Equal(t, want, got, text)
		assert.LessOrEqual(t, kittext.Length(got), fallbackTitleLength, text)
	}
}

func TestAFolderThatTakesTooLongToCheckIsNotJudged(t *testing.T) {
	dir := t.TempDir()
	ok, err := checkFolderWithin(t.Context(), dir, time.Minute)
	assert.True(t, ok)
	require.NoError(t, err)
	ok, err = checkFolderWithin(t.Context(), dir+"/gone", time.Minute)
	assert.True(t, ok)
	require.ErrorIs(t, err, ErrInvalidArgument)

	cancelled, cancel := context.WithCancel(t.Context())
	cancel()
	ok, err = checkFolderWithin(cancelled, dir, time.Minute)
	assert.False(t, ok)
	require.NoError(t, err)

	ok, err = checkFolderWithin(t.Context(), dir, time.Nanosecond)
	if ok {
		require.NoError(t, err, "a check that beats the timeout still judges")
	}
}

func TestACommandWaitsForTheRecoveryOfItsSession(t *testing.T) {
	s, _, _ := newService(t)
	release := make(chan struct{})
	ran := make(chan struct{})
	r := &recovery{userID: "usr_1", sess: &hubloov1.Session{Id: "ses_1"}, done: make(chan struct{}), fn: func(context.Context) {
		close(ran)
		<-release
	}}
	s.recoveries["ses_1"] = r
	cancelled, cancel := context.WithCancel(t.Context())

	waited := make(chan error, 1)
	go func() { waited <- s.recovered(cancelled, "usr_1", "ses_1") }()
	<-ran
	cancel()
	require.ErrorIs(t, <-waited, context.Canceled, "a command gives up with its context")
	s.claim(r)
	close(release)

	require.NoError(t, s.recovered(t.Context(), "usr_1", "ses_1"))
	require.NoError(t, s.recovered(t.Context(), "usr_1", "ses_none"))
	assert.Empty(t, s.recoveries)
}

func TestACommandIsRefusedOnceTheServiceStopsBeforeItsSessionRecovered(t *testing.T) {
	s, _, _ := newService(t)
	r := &recovery{userID: "usr_1", sess: &hubloov1.Session{Id: "ses_1"}, done: make(chan struct{}), fn: func(context.Context) {
		t.Error("a recovery runs once the service stops")
	}}
	s.recoveries["ses_1"] = r
	require.NoError(t, s.Shutdown(t.Context()))

	require.ErrorIs(t, s.recovered(t.Context(), "usr_1", "ses_1"), ErrShuttingDown)
	s.claim(r)
}

func TestASessionArchivedBeforeItsTurnToBeFollowedIsLeftAlone(t *testing.T) {
	s, db, owner := newService(t)
	sess := &hubloov1.Session{Kind: DefaultKind, Archived: true}
	require.NoError(t, sessionsqlite.New(db).Create(t.Context(), owner, sess))

	s.followLater(t.Context(), owner, sess.GetId())
	s.followLater(t.Context(), owner, "ses_gone")

	s.inspector.(*inspectormocks.Inspector).AssertNotCalled(t, "Follow", mock.Anything, mock.Anything, mock.Anything)
}

func TestACommandOnTheSessionOfAnotherUserRecoversNothing(t *testing.T) {
	s, db, owner := newService(t)
	sess := &hubloov1.Session{Kind: DefaultKind, State: hubloov1.SessionState_SESSION_STATE_INTERRUPTED}
	require.NoError(t, sessionsqlite.New(db).Create(t.Context(), owner, sess))
	s.recoveries[sess.GetId()] = &recovery{userID: owner, sess: sess, done: make(chan struct{}), fn: func(context.Context) {
		t.Error("the session of a user recovers on the command of another")
	}}
	const other = "usr_other"
	title := "x"

	_, err := s.Update(t.Context(), other, &hubloov1.UpdateSessionRequest{SessionId: sess.GetId(), Title: &title})
	require.ErrorIs(t, err, session.ErrNotFound)
	_, err = s.Complete(t.Context(), other, &hubloov1.CompleteSessionRequest{SessionId: sess.GetId()})
	require.ErrorIs(t, err, session.ErrNotFound)
	require.ErrorIs(t, s.Unarchive(t.Context(), other, &hubloov1.UnarchiveSessionRequest{SessionId: sess.GetId()}), session.ErrNotFound)
	require.ErrorIs(t, s.Send(t.Context(), other, &hubloov1.SendMessageRequest{SessionId: sess.GetId(), Text: "x"}), session.ErrNotFound)
	require.ErrorIs(t, s.Delete(t.Context(), other, &hubloov1.DeleteSessionRequest{SessionId: sess.GetId()}), session.ErrNotFound)

	s.mu.Lock()
	defer s.mu.Unlock()
	assert.False(t, s.recoveries[sess.GetId()].started, "nothing recovered")
}

func TestAnAgentThatStoppedLeavesFreshMenusAsTheyAre(t *testing.T) {
	s, _, owner := newService(t)
	now := time.Now()
	s.now = func() time.Time { return now }
	sess := &hubloov1.Session{Id: "ses_1", Kind: DefaultKind}
	key := menuKey{userID: owner, folder: "/work"}
	models, commands := key, key
	models.menu, commands.menu = menuModels, menuCommands
	s.menus.put(t.Context(), models, &hubloov1.ListModelsResponse{Models: []*hubloov1.Model{{Id: "opus"}}}, now)
	s.menus.put(t.Context(), commands, &hubloov1.ListCommandsResponse{Commands: []*hubloov1.Command{{Name: "review"}}}, now)
	gone := &liveRun{}

	got, err := s.fetchMenus(t.Context(), owner, sess, key, gone, false)

	require.NoError(t, err, "no agent starts aside: this service has no executor to start one")
	assert.Equal(t, "opus", got.models.GetModels()[0].GetId())
	assert.Equal(t, "review", got.commands.GetCommands()[0].GetName())
	now = now.Add(menuStaleAfter)
	_, err = s.fetchMenus(t.Context(), owner, sess, key, gone, false)
	require.ErrorIs(t, err, ErrUnavailable, "stale menus need an agent aside")
}

func TestPruningForgetsTheOldMenusInMemoryToo(t *testing.T) {
	s, _, owner := newService(t)
	now := time.Now()
	old := menuKey{menu: menuCommands, userID: owner, folder: "/old"}
	recent := menuKey{menu: menuCommands, userID: owner, folder: "/recent"}
	theirs := menuKey{menu: menuCommands, userID: "usr_other", folder: "/old"}
	listed := &hubloov1.ListCommandsResponse{Commands: []*hubloov1.Command{{Name: "review"}}}
	s.menus.put(t.Context(), old, listed, now.Add(-MenuRetention-time.Hour))
	s.menus.put(t.Context(), recent, listed, now)
	s.menus.put(t.Context(), theirs, listed, now.Add(-MenuRetention-time.Hour))

	s.prune(t.Context(), owner)

	s.menus.mu.Lock()
	defer s.menus.mu.Unlock()
	assert.NotContains(t, s.menus.entries, old)
	assert.Contains(t, s.menus.entries, recent)
	assert.Contains(t, s.menus.entries, theirs, "the menus of another user are pruned with that user")
}

func TestTheTextStreamedIsGivenOnlyAfterTheTextItFollows(t *testing.T) {
	lr := &liveRun{streamed: map[string]*streamedText{}}
	lr.keepText("itm_1", 5)

	assert.Equal(t, int64(5), lr.streamText("itm_1", "!"))
	assert.Equal(t, int64(6), lr.streamText("itm_1", "?"))

	assert.Equal(t, "!?", lr.streamedPast("itm_1", 5))
	assert.Empty(t, lr.streamedPast("itm_1", 3), "a page read before the text kept now")
	assert.Empty(t, lr.streamedPast("itm_2", 0), "an item the agent writes nothing into")
	lr.keepText("itm_1", 7)
	assert.Empty(t, lr.streamedPast("itm_1", 7), "the text kept holds what was streamed")
	assert.Equal(t, int64(0), lr.streamText("itm_3", "a"), "an item kept without text")
}

func TestAPendingEffortWaitsForTheCards(t *testing.T) {
	s, _, _ := newService(t)
	lr := &liveRun{sessionID: "ses_1"}
	idle := &hubloov1.Session{Id: "ses_1", State: hubloov1.SessionState_SESSION_STATE_WAITING, EffortPending: true}
	require.True(t, s.restartDue(lr, idle), "an idle agent takes its pending effort at once")

	s.waits.Open("ses_1", "crd_1", nil)

	assert.False(t, s.restartDue(lr, idle), "an agent whose card waits is in the middle of its turn")
	s.waits.Close("ses_1", "crd_1")
	assert.True(t, s.restartDue(lr, idle))
}
