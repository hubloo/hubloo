package sqlite_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/rs/zerolog"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	eventsqlite "github.com/hubloo/hubloo/internal/event/sqlite"
	historysqlite "github.com/hubloo/hubloo/internal/history/sqlite"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/store/sqlite"
	"github.com/hubloo/hubloo/internal/store/storetest"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	storetest.Run(t, func(t *testing.T) storetest.Repositories {
		db := sqlitetest.Open(t)
		return storetest.Repositories{
			Users: usersqlite.New(db), Sessions: sessionsqlite.New(db), Items: itemsqlite.New(db, zerolog.Nop()),
			Events: eventsqlite.New(db), Imports: historysqlite.New(db), Store: sqlite.New(db, zerolog.Nop()),
		}
	})
}

func TestWithTxFailsOnAClosedDatabase(t *testing.T) {
	db := sqlitetest.Open(t)
	require.NoError(t, db.Close())

	err := sqlite.New(db, zerolog.Nop()).WithTx(t.Context(), func(context.Context, store.Tx) error { return nil })

	require.ErrorContains(t, err, "begin a unit of work")
}

func TestModuleProvidesTheStore(t *testing.T) {
	var s store.Store
	fxtest.New(t, fx.Supply(sqlitetest.Open(t), zerolog.Nop()), sqlite.Module, fx.Populate(&s)).RequireStart().RequireStop()

	assert.NotNil(t, s)
}

func TestASlowUnitOfWorkIsLoggedWithTheFunctionsThatRanIt(t *testing.T) {
	defer sqlite.SetSlowUnit(20 * time.Millisecond)()
	var logs bytes.Buffer
	s := sqlite.New(sqlitetest.Open(t), zerolog.New(&logs))

	require.NoError(t, s.WithTx(t.Context(), func(context.Context, store.Tx) error {
		time.Sleep(40 * time.Millisecond)
		return nil
	}))

	line := decodeLog(t, &logs)
	assert.Equal(t, "slow unit of work", line["message"])
	assert.Equal(t, "warn", line["level"])
	assert.GreaterOrEqual(t, line["held"], 40.0)
	assert.Contains(t, line["unit"], "TestASlowUnitOfWorkIsLoggedWithTheFunctionsThatRanIt")
	assert.NotContains(t, line["unit"], "internal/store/sqlite.")
	assert.NotContains(t, line["unit"], "github.com/hubloo/hubloo/")
}

func TestAUnitOfWorkUndoneIsMeasuredToo(t *testing.T) {
	defer sqlite.SetSlowUnit(20 * time.Millisecond)()
	var logs bytes.Buffer
	s := sqlite.New(sqlitetest.Open(t), zerolog.New(&logs))
	failed := errors.New("failed")

	err := s.WithTx(t.Context(), func(context.Context, store.Tx) error {
		time.Sleep(40 * time.Millisecond)
		return failed
	})

	require.ErrorIs(t, err, failed)
	assert.Equal(t, "slow unit of work", decodeLog(t, &logs)["message"])
}

func TestAUnitOfWorkThatWaitedForTheWriteLockIsLogged(t *testing.T) {
	defer sqlite.SetSlowUnit(50 * time.Millisecond)()
	db := sqlitetest.Open(t)
	var logs bytes.Buffer
	s := sqlite.New(db, zerolog.New(&logs))
	holder, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	released := make(chan struct{})
	go func() {
		defer close(released)
		time.Sleep(300 * time.Millisecond)
		_ = holder.Rollback()
	}()

	require.NoError(t, s.WithTx(t.Context(), func(context.Context, store.Tx) error { return nil }))
	<-released

	assert.GreaterOrEqual(t, decodeLog(t, &logs)["waited"], 50.0)
}

func TestAQuickUnitOfWorkIsNotLogged(t *testing.T) {
	var logs bytes.Buffer
	s := sqlite.New(sqlitetest.Open(t), zerolog.New(&logs))

	require.NoError(t, s.WithTx(t.Context(), func(context.Context, store.Tx) error { return nil }))

	assert.Empty(t, logs.String())
}

func TestASlowReadIsNotLogged(t *testing.T) {
	defer sqlite.SetSlowUnit(20 * time.Millisecond)()
	var logs bytes.Buffer
	s := sqlite.New(sqlitetest.Open(t), zerolog.New(&logs))

	require.NoError(t, s.Read(t.Context(), func(context.Context, store.Tx) error {
		time.Sleep(100 * time.Millisecond)
		return nil
	}))

	assert.Empty(t, logs.String())
}

// decodeLog returns the one line logs holds, decoded.
func decodeLog(t *testing.T, logs *bytes.Buffer) map[string]any {
	t.Helper()
	lines := strings.Split(strings.TrimSpace(logs.String()), "\n")
	require.Len(t, lines, 1, logs.String())
	var line map[string]any
	require.NoError(t, json.Unmarshal([]byte(lines[0]), &line))
	return line
}

func TestAUnitOfWorkThatWaitedInVainIsLogged(t *testing.T) {
	defer sqlite.SetSlowUnit(50 * time.Millisecond)()
	db := sqlitetest.Open(t)
	var logs bytes.Buffer
	s := sqlite.New(db, zerolog.New(&logs))
	holder, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	t.Cleanup(func() { _ = holder.Rollback() })
	ctx, cancel := context.WithTimeout(t.Context(), 200*time.Millisecond)
	defer cancel()

	err = s.WithTx(ctx, func(context.Context, store.Tx) error { return nil })

	require.ErrorContains(t, err, "begin a unit of work")
	line := decodeLog(t, &logs)
	assert.GreaterOrEqual(t, line["waited"], 50.0)
	// The end of the context interrupts the wait wherever it stands, the lock, a new connection or
	// a statement: the log carries the error returned, whatever it says.
	logged, ok := line["error"].(string)
	require.True(t, ok, "the log carries the error")
	assert.NotEmpty(t, logged)
	assert.Contains(t, err.Error(), logged)
	assert.Contains(t, line["unit"], "TestAUnitOfWorkThatWaitedInVainIsLogged")
}
