package sqlite_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/event"
	"github.com/hubloo/hubloo/internal/event/eventtest"
	"github.com/hubloo/hubloo/internal/event/sqlite"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	eventtest.Run(t, func(t *testing.T) eventtest.Repositories {
		db := sqlitetest.Open(t)
		return eventtest.Repositories{Users: usersqlite.New(db), Events: sqlite.New(db)}
	})
}

func TestTheSessionOfTheEventIsKept(t *testing.T) {
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	log := sqlite.New(db)
	_, err = log.Append(t.Context(), owner.ID, eventtest.ItemChanged("ses_1", "itm_1"))
	require.NoError(t, err)

	var sessionID string
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT session_id FROM events").Scan(&sessionID))

	assert.Equal(t, "ses_1", sessionID)
}

func TestTheEventsOfASessionMarkedDeletedReadAsItsDeletionWhateverTheyHold(t *testing.T) {
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	sessions := sessionsqlite.New(db)
	s := sessiontest.Full()
	require.NoError(t, sessions.Create(t.Context(), owner.ID, s))
	log := sqlite.New(db)
	appended := eventtest.ItemChanged(s.GetId(), "itm_1")
	_, err = log.Append(t.Context(), owner.ID, appended)
	require.NoError(t, err)
	_, err = sessions.Delete(t.Context(), owner.ID, s.GetId())
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "UPDATE events SET payload = x'ff'")
	require.NoError(t, err)

	events, err := log.After(t.Context(), owner.ID, 0, 10)

	require.NoError(t, err)
	require.Len(t, events, 1)
	want := event.Deleted(s.GetId())
	want.Seq, want.Time = appended.GetSeq(), appended.GetTime()
	eventtest.Equal(t, want, events[0])
}

func TestACorruptEventIsAnError(t *testing.T) {
	db := sqlitetest.Open(t)
	owner, err := usersqlite.New(db).EnsureDefault(t.Context())
	require.NoError(t, err)
	log := sqlite.New(db)
	_, err = log.Append(t.Context(), owner.ID, eventtest.SessionChanged("ses_1"))
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "UPDATE events SET payload = x'ff'")
	require.NoError(t, err)

	_, err = log.After(t.Context(), owner.ID, 0, 10)

	require.ErrorContains(t, err, "decode the event 1")
}

func TestFailuresOfTheDatabaseAreReturned(t *testing.T) {
	db := sqlitetest.Open(t)
	log := sqlite.New(db)
	require.NoError(t, db.Close())

	_, err := log.Append(t.Context(), "usr_1", eventtest.SessionChanged("ses_1"))
	require.Error(t, err)
	_, err = log.After(t.Context(), "usr_1", 0, 10)
	require.Error(t, err)
	_, err = log.Cursor(t.Context(), "usr_1")
	require.Error(t, err)
}

func TestModuleProvidesTheLog(t *testing.T) {
	var log event.EventLog
	fxtest.New(t, fx.Supply(sqlitetest.Open(t)), sqlite.Module, fx.Populate(&log)).RequireStart().RequireStop()

	assert.NotNil(t, log)
}
