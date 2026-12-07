package sessionservice_test

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/event"
	eventsqlite "github.com/hubloo/hubloo/internal/event/sqlite"
	"github.com/hubloo/hubloo/internal/executor"
	"github.com/hubloo/hubloo/internal/executor/claudecode"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/history/storesink"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
)

func TestDuplicateStartsAnEmptySessionInTheSameFolderWithTheSameSettings(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	require.NoError(t, e.updater.SetTitle(t.Context(), e.owner, s.GetId(), "Fix the login"))
	converse(t, e, run)
	req := &hubloov1.DuplicateSessionRequest{SessionId: s.GetId(), CommandId: "cmd_d"}

	duplicate, err := e.service.Duplicate(t.Context(), e.owner, req)
	require.NoError(t, err)
	again, err := e.service.Duplicate(t.Context(), e.owner, req)
	require.NoError(t, err)

	assert.NotEqual(t, s.GetId(), duplicate.GetId())
	assert.Equal(t, duplicate.GetId(), again.GetId(), "a repeat answers the first duplicate")
	assert.Equal(t, work, duplicate.GetCwd())
	assert.Equal(t, "Fix the login", duplicate.GetTitle())
	assert.Equal(t, waiting, duplicate.GetState())
	assert.Equal(t, "opus", duplicate.GetSettings().GetModel())
	assert.Empty(t, duplicate.GetSettings().GetEnv()["ANTHROPIC_API_KEY"], "the answer is redacted")
	stored, err := e.sessions.Get(t.Context(), e.owner, duplicate.GetId())
	require.NoError(t, err)
	assert.Equal(t, "sk-secret", stored.GetSettings().GetEnv()["ANTHROPIC_API_KEY"], "the duplicate keeps the settings")
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: duplicate.GetId()})
	require.NoError(t, err)
	assert.Empty(t, items.GetItems())
	claimed, started, err := e.sessions.ExecutorSessionID(t.Context(), e.owner, duplicate.GetId())
	require.NoError(t, err)
	assert.NotEmpty(t, claimed)
	assert.False(t, started, "its agent starts afresh with its first message")
	assert.Equal(t, 1, e.exec.count(), "no agent starts before the first message")

	_, err = e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: "ses_x"})
	require.ErrorIs(t, err, session.ErrNotFound)
}

func TestDuplicatingASessionWhoseFolderIsGoneIsRefused(t *testing.T) {
	e := newEnv(t)
	folder, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: folder})
	require.NoError(t, err)
	e.exec.next(t)
	req := &hubloov1.DuplicateSessionRequest{SessionId: s.GetId(), CommandId: "cmd_d"}
	first, err := e.service.Duplicate(t.Context(), e.owner, req)
	require.NoError(t, err)
	require.NoError(t, os.Remove(folder))

	_, err = e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: s.GetId()})
	require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)
	again, err := e.service.Duplicate(t.Context(), e.owner, req)
	require.NoError(t, err)
	assert.Equal(t, first.GetId(), again.GetId(), "a repeat answers the duplicate it made")
	sessions, err := e.service.List(t.Context(), e.owner, &hubloov1.ListSessionsRequest{})
	require.NoError(t, err)
	assert.Len(t, sessions.GetSessions(), 2, "the refused duplicate is not kept")
}

func TestForkingASessionWhoseFolderIsGoneIsRefused(t *testing.T) {
	e := newEnv(t)
	folder, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: folder})
	require.NoError(t, err)
	e.exec.next(t)
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	req := &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1", CommandId: "cmd_f"}
	first, err := e.service.Fork(t.Context(), e.owner, req)
	require.NoError(t, err)
	require.NoError(t, os.Remove(folder))

	_, err = e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)
	again, err := e.service.Fork(t.Context(), e.owner, req)
	require.NoError(t, err)
	assert.Equal(t, first.GetSession().GetId(), again.GetSession().GetId(), "a repeat answers the fork it made")
	assert.Equal(t, 1, e.exec.count(), "no agent starts in a folder that is gone")
}

func TestDeleteEndsTheAgentAndErasesTheSession(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	kept, _ := e.create(t)
	converse(t, e, run)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	req := &hubloov1.DeleteSessionRequest{SessionId: s.GetId(), CommandId: "cmd_x"}

	require.NoError(t, e.service.Delete(t.Context(), e.owner, req))
	require.NoError(t, e.service.Delete(t.Context(), e.owner, req), "a repeat changes nothing")

	_, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.ErrorIs(t, err, session.ErrNotFound)
	_, err = e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.ErrorIs(t, err, session.ErrNotFound)
	_, err = e.service.Get(t.Context(), e.owner, kept.GetId())
	require.NoError(t, err)
	assert.Contains(t, e.inspector.unfollows, s.GetId())
	frame := e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetSession().GetDeleted() })
	assert.True(t, proto.Equal(event.Deleted(s.GetId()).GetSession(), frame.GetEvent().GetSession()))

	events, err := eventsqlite.New(e.db).After(t.Context(), e.owner, 0, 0)
	require.NoError(t, err)
	for i, ev := range events {
		assert.Equal(t, int64(i+1), ev.GetSeq(), "the journal keeps its numbering")
		if event.SessionID(ev) == s.GetId() {
			assert.True(t, proto.Equal(event.Deleted(s.GetId()).GetSession(), ev.GetSession()),
				"the journal keeps nothing of the session: %v", ev)
		}
	}
	assert.True(t, events[len(events)-1].GetSession().GetDeleted())
	var named int
	require.NoError(t, e.db.QueryRowContext(t.Context(),
		"SELECT count(*) FROM events WHERE session_id = ? AND payload <> ?", s.GetId(), erased(t, s.GetId())).Scan(&named))
	assert.Positive(t, named, "the deletion leaves the events of the session as they were, to the purge")

	require.ErrorIs(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: s.GetId()}),
		session.ErrNotFound)
}

// erased returns what the journal holds of an event once the purge has rewritten it.
func erased(t *testing.T, sessionID string) []byte {
	t.Helper()
	payload, err := eventsqlite.Payload(event.Deleted(sessionID))
	require.NoError(t, err)
	return payload
}

func TestADeleteAnswersBeforeItsAgentStops(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.mu.Lock()
	run.stopHangs = true
	run.mu.Unlock()
	var before int
	require.NoError(t, e.db.QueryRowContext(t.Context(),
		"SELECT COUNT(*) FROM items WHERE session_id = ?", s.GetId()).Scan(&before))

	require.NoError(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: s.GetId()}))
	inspected := e.inspector.applied()

	_, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.ErrorIs(t, err, session.ErrNotFound, "the session leaves while its agent stops")
	e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetSession().GetDeleted() })
	// What the agent says until it ends is dropped: nothing of it is written nor published.
	run.emit(executor.StateChanged{State: working}, executor.ItemUpserted{Item: &hubloov1.Item{
		Id: "exec_late", Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "late"}},
	}}, executor.Live{Event: &hubloov1.LiveEvent{Change: &hubloov1.LiveEvent_Activity{Activity: &hubloov1.Activity{}}}})
	run.exit(executor.ExitStopped)
	sessionservice.WaitBehind(e.service)
	var after int
	require.NoError(t, e.db.QueryRowContext(t.Context(),
		"SELECT COUNT(*) FROM items WHERE session_id = ?", s.GetId()).Scan(&after))
	assert.Equal(t, before, after)
	assert.Equal(t, inspected, e.inspector.applied(), "the inspector is given nothing more")
	for {
		select {
		case f := <-e.sub.Frames():
			assert.Nil(t, f.GetLive(), "no live event of the deleted session")
			assert.NotEqual(t, s.GetId(), f.GetEvent().GetItem().GetSessionId(), "no item of the deleted session")
			assert.True(t, f.GetEvent().GetSession() == nil || f.GetEvent().GetSession().GetDeleted(),
				"no change of the deleted session")
			continue
		default:
		}
		break
	}
}

func TestTheImportLeavesTheConversationOfADeletedSessionAlone(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	agentSession, _, err := e.sessions.ExecutorSessionID(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	require.NotEmpty(t, agentSession)
	registry, err := agenttools.NewRegistryOf()
	require.NoError(t, err)
	sink := storesink.New(storesqlite.New(e.db, zerolog.Nop()), claudecode.NewHistoryTranslator(registry), e.watcher, fakeMachine{},
		func(string, []*hubloov1.Event) {}, history.NewLiveSet(), e.inspector, zerolog.Nop())

	require.NoError(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: s.GetId()}))
	err = sink.Write(t.Context(), e.owner, history.Write{
		Conversation: history.Conversation{ID: agentSession, Cwd: work}, Replace: true, Last: true,
	})

	require.ErrorIs(t, err, history.ErrNotImported)
	require.ErrorIs(t, err, history.ErrConversationDeleted)
	sessions, err := e.service.List(t.Context(), e.owner, &hubloov1.ListSessionsRequest{IncludeArchived: true})
	require.NoError(t, err)
	assert.Empty(t, sessions.GetSessions())
}

func TestASubAgentIsDeletedOnlyWithItsSession(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	sub := &hubloov1.Session{Kind: "claude_code", Cwd: work, ParentSessionId: s.GetId()}
	require.NoError(t, e.sessions.Create(t.Context(), e.owner, sub))

	err := e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: sub.GetId()})
	require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)
	_, err = e.service.Get(t.Context(), e.owner, sub.GetId())
	require.NoError(t, err)

	require.NoError(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: s.GetId()}))
	_, err = e.service.Get(t.Context(), e.owner, sub.GetId())
	require.ErrorIs(t, err, session.ErrNotFound)
}

func TestASessionRunsInTheFolderItsLinkLeadsTo(t *testing.T) {
	target, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	link := filepath.Join(t.TempDir(), "link")
	require.NoError(t, os.Symlink(target, link))
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})

	s, err := before.service.Create(t.Context(), before.owner, &hubloov1.CreateSessionRequest{Cwd: link + "/"})
	require.NoError(t, err)
	sessionservice.WaitBehind(before.service)
	assert.Equal(t, target, s.GetCwd())
	assert.Equal(t, target, before.exec.spec(0).Cwd)

	// A session given the link before the service resolved it.
	_, err = db.ExecContext(t.Context(), "UPDATE sessions SET cwd = ? WHERE id = ?", link, s.GetId())
	require.NoError(t, err)
	duplicate, err := before.service.Duplicate(t.Context(), before.owner, &hubloov1.DuplicateSessionRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, target, duplicate.GetCwd())
	forked, err := before.service.Fork(t.Context(), before.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_none"})
	require.NoError(t, err)
	assert.Equal(t, target, forked.GetSession().GetCwd())
}

func TestTheFolderResolverMovesTheOlderSessionsOnce(t *testing.T) {
	target, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	link := filepath.Join(t.TempDir(), "link")
	require.NoError(t, os.Symlink(target, link))
	e := newEnv(t)
	linked, _ := e.create(t)
	archived, _ := e.create(t)
	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: archived.GetId()}))
	_, err = e.db.ExecContext(t.Context(), "UPDATE sessions SET cwd = ?", link)
	require.NoError(t, err)
	dir := t.TempDir()
	resolver := func(timeout time.Duration) *sessionservice.FolderResolver {
		return sessionservice.NewFolderResolver(storesqlite.New(e.db, zerolog.Nop()), e.bus, e.sessions, e.users, dir, timeout, zerolog.Nop())
	}

	// A folder that cannot answer in time leaves the work to the next start.
	require.NoError(t, resolver(0).Run(t.Context()))
	assert.NoFileExists(t, filepath.Join(dir, "folders-resolved"))

	r := resolver(time.Minute)
	require.NoError(t, r.Start(t.Context()))
	require.Eventually(t, func() bool {
		_, err := os.Stat(filepath.Join(dir, "folders-resolved"))
		return err == nil
	}, waitFor, time.Millisecond)
	require.NoError(t, r.Stop(t.Context()))
	got, err := e.service.Get(t.Context(), e.owner, linked.GetId())
	require.NoError(t, err)
	assert.Equal(t, target, got.GetCwd(), "the folder of an older session is resolved")
	untouched, err := e.service.Get(t.Context(), e.owner, archived.GetId())
	require.NoError(t, err)
	assert.Equal(t, link, untouched.GetCwd(), "an archived session is left as it is")

	_, err = e.db.ExecContext(t.Context(), "UPDATE sessions SET cwd = ? WHERE id = ?", link, linked.GetId())
	require.NoError(t, err)
	again := resolver(time.Minute)
	require.NoError(t, again.Start(t.Context()))
	require.NoError(t, again.Stop(t.Context()))
	kept, err := e.service.Get(t.Context(), e.owner, linked.GetId())
	require.NoError(t, err)
	assert.Equal(t, link, kept.GetCwd(), "the resolution runs once")
}
