package sessionservice_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/event"
	eventsqlite "github.com/hubloo/hubloo/internal/event/sqlite"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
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
	assert.Equal(t, "/work", duplicate.GetCwd())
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

	require.ErrorIs(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: s.GetId()}),
		session.ErrNotFound)
}

func TestADeleteWhoseAgentCannotStopCanBeGivenAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.mu.Lock()
	run.stopErr = assert.AnError
	run.mu.Unlock()
	req := &hubloov1.DeleteSessionRequest{SessionId: s.GetId(), CommandId: "cmd_x"}

	require.ErrorIs(t, e.service.Delete(t.Context(), e.owner, req), assert.AnError)
	_, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err, "the session stays until its agent stops")

	run.mu.Lock()
	run.stopErr = nil
	run.mu.Unlock()
	require.NoError(t, e.service.Delete(t.Context(), e.owner, req))
	_, err = e.service.Get(t.Context(), e.owner, s.GetId())
	require.ErrorIs(t, err, session.ErrNotFound)
}
