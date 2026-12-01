package stream_test

import (
	"context"
	"encoding/hex"
	"errors"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/types/known/timestamppb"

	eventmocks "github.com/hubloo/hubloo/internal/event/mocks"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	sessionmocks "github.com/hubloo/hubloo/internal/session/mocks"
	"github.com/hubloo/hubloo/internal/store"
	storemocks "github.com/hubloo/hubloo/internal/store/mocks"
	"github.com/hubloo/hubloo/internal/stream"
)

func sessionAt(id string, nanos int64) *hubloov1.Session {
	return &hubloov1.Session{Id: id, UpdateTime: timestamppb.New(time.Unix(0, nanos))}
}

// The app computes the same digest: its tests hold this vector too.
func TestSessionsDigestHashesTheSessionsSortedByID(t *testing.T) {
	digest := stream.SessionsDigest([]*hubloov1.Session{
		sessionAt("ses_b", 1764496800000000123),
		sessionAt("ses_a", 1500000000),
	})

	assert.Equal(t, "ba0035a745b21a3c4020dba962139c953714c30bb3820c6dd1b542d52b654936", hex.EncodeToString(digest))
}

func TestSessionsDigestChangesWithTheSessions(t *testing.T) {
	base := stream.SessionsDigest([]*hubloov1.Session{sessionAt("ses_a", 1), sessionAt("ses_b", 2)})

	assert.Equal(t, base, stream.SessionsDigest([]*hubloov1.Session{sessionAt("ses_b", 2), sessionAt("ses_a", 1)}))
	assert.NotEqual(t, base, stream.SessionsDigest([]*hubloov1.Session{sessionAt("ses_a", 1), sessionAt("ses_b", 3)}))
	assert.NotEqual(t, base, stream.SessionsDigest([]*hubloov1.Session{sessionAt("ses_a", 1)}))
	assert.Equal(t,
		"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
		hex.EncodeToString(stream.SessionsDigest(nil)))
}

// stateStore is a store whose units of work read events and sessions.
func stateStore(t *testing.T) (*storemocks.Store, *eventmocks.EventLog, *sessionmocks.SessionRepository) {
	t.Helper()
	st := storemocks.NewStore(t)
	tx := storemocks.NewTx(t)
	events := eventmocks.NewEventLog(t)
	sessions := sessionmocks.NewSessionRepository(t)
	tx.EXPECT().Events().Return(events).Maybe()
	tx.EXPECT().Sessions().Return(sessions).Maybe()
	st.EXPECT().Read(mock.Anything, mock.Anything).RunAndReturn(
		func(ctx context.Context, fn func(context.Context, store.Tx) error) error { return fn(ctx, tx) })
	return st, events, sessions
}

func versions(sessions ...*hubloov1.Session) []session.Version {
	out := make([]session.Version, 0, len(sessions))
	for _, sess := range sessions {
		out = append(out, session.Version{ID: sess.GetId(), UpdateTime: sess.GetUpdateTime().AsTime()})
	}
	return out
}

func TestStoreStateSourceReadsTheCursorAndTheSessionsAtOnce(t *testing.T) {
	st, events, sessions := stateStore(t)
	listed := []*hubloov1.Session{sessionAt("ses_a", 1), sessionAt("ses_b", 2)}
	events.EXPECT().Cursor(mock.Anything, "usr_a").Return(42, nil)
	sessions.EXPECT().Versions(mock.Anything, "usr_a").Return(versions(listed...), nil)

	got, err := stream.NewStoreStateSource(st).Fingerprint(t.Context(), "usr_a")

	require.NoError(t, err)
	assert.Equal(t, int64(42), got.GetCursor())
	assert.Equal(t, stream.SessionsDigest(listed), got.GetSessions())
	assert.Equal(t, stream.SessionsDigest(listed), got.GetActiveSessions())
}

func TestStoreStateSourceDigestsTheSessionsNotArchivedApart(t *testing.T) {
	st, events, sessions := stateStore(t)
	active, archived := sessionAt("ses_a", 1), sessionAt("ses_b", 2)
	held := versions(active, archived)
	held[1].Archived = true
	events.EXPECT().Cursor(mock.Anything, "usr_a").Return(7, nil)
	sessions.EXPECT().Versions(mock.Anything, "usr_a").Return(held, nil)

	got, err := stream.NewStoreStateSource(st).Fingerprint(t.Context(), "usr_a")

	require.NoError(t, err)
	assert.Equal(t, stream.SessionsDigest([]*hubloov1.Session{active, archived}), got.GetSessions())
	assert.Equal(t, stream.SessionsDigest([]*hubloov1.Session{active}), got.GetActiveSessions())
	assert.Len(t, held, 2, "the versions read stay whole")
}

func TestStoreStateSourceReadsTheSessionsAgainOnlyOnceTheCursorMoved(t *testing.T) {
	st, events, sessions := stateStore(t)
	before := []*hubloov1.Session{sessionAt("ses_a", 1)}
	after := []*hubloov1.Session{sessionAt("ses_a", 2)}
	events.EXPECT().Cursor(mock.Anything, "usr_a").Return(5, nil).Twice()
	sessions.EXPECT().Versions(mock.Anything, "usr_a").Return(versions(before...), nil).Once()
	source := stream.NewStoreStateSource(st)

	first, err := source.Fingerprint(t.Context(), "usr_a")
	require.NoError(t, err)
	again, err := source.Fingerprint(t.Context(), "usr_a")
	require.NoError(t, err)
	events.EXPECT().Cursor(mock.Anything, "usr_a").Return(6, nil).Once()
	sessions.EXPECT().Versions(mock.Anything, "usr_a").Return(versions(after...), nil).Once()
	moved, err := source.Fingerprint(t.Context(), "usr_a")
	require.NoError(t, err)

	assert.Equal(t, stream.SessionsDigest(before), again.GetSessions())
	assert.Equal(t, first.GetSessions(), again.GetSessions())
	assert.Equal(t, int64(6), moved.GetCursor())
	assert.Equal(t, stream.SessionsDigest(after), moved.GetSessions())
}

func TestStoreStateSourceFailsWithTheCursor(t *testing.T) {
	st, events, _ := stateStore(t)
	events.EXPECT().Cursor(mock.Anything, "usr_a").Return(0, errors.New("disk"))

	_, err := stream.NewStoreStateSource(st).Fingerprint(t.Context(), "usr_a")

	require.ErrorContains(t, err, "read the cursor: disk")
}

func TestStoreStateSourceFailsWithTheSessions(t *testing.T) {
	st, events, sessions := stateStore(t)
	events.EXPECT().Cursor(mock.Anything, "usr_a").Return(3, nil)
	sessions.EXPECT().Versions(mock.Anything, "usr_a").Return(nil, errors.New("disk"))

	_, err := stream.NewStoreStateSource(st).Fingerprint(t.Context(), "usr_a")

	require.ErrorContains(t, err, "list the sessions: disk")
}
