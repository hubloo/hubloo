// Package storetest is the contract every Store passes.
package storetest

import (
	"context"
	"errors"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/event"
	"github.com/hubloo/hubloo/internal/event/eventtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/item/itemtest"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
)

// Repositories are the store the contract runs against and the repositories that read it from
// outside any unit of work.
type Repositories struct {
	Users    user.UserRepository
	Sessions session.SessionRepository
	Items    item.ItemRepository
	Events   event.EventLog
	Imports  history.ImportRepository
	Store    store.Store
}

var errFailure = errors.New("failure")

// Run runs the contract against the repositories open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("keeps an item and its event together", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)
		it := itemtest.Text(sessionID, "done")

		err := repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
			return writeItemAndEvent(ctx, tx, owner, it, &hubloov1.Event{})
		})

		require.NoError(t, err)
		got, err := repos.Items.Get(t.Context(), owner, it.GetId())
		require.NoError(t, err)
		itemtest.Equal(t, it, got)
		events, err := repos.Events.After(t.Context(), owner, 0, 10)
		require.NoError(t, err)
		require.Len(t, events, 1)
		assert.Equal(t, it.GetId(), events[0].GetItem().GetId())
	})

	t.Run("undoes the item when the work fails after writing it", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)

		err := repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
			require.NoError(t, writeItemAndEvent(ctx, tx, owner, itemtest.Text(sessionID, "lost"), &hubloov1.Event{}))
			return errFailure
		})

		require.ErrorIs(t, err, errFailure)
		assertNothingWritten(t, repos, owner, sessionID)
	})

	t.Run("keeps the state of an import with its items, or neither", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)
		state := history.ImportState{SessionID: sessionID, Cursor: history.Cursor{"": 1}, Size: 1}
		work := func(fail bool) error {
			return repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
				if err := tx.Items().Clear(ctx, owner, sessionID); err != nil {
					return err //nolint:wrapcheck // the contract checks the errors of the repositories
				}
				if err := tx.Items().Upsert(ctx, owner, itemtest.Text(sessionID, "imported")); err != nil {
					return err //nolint:wrapcheck // the contract checks the errors of the repositories
				}
				if err := tx.Imports().Put(ctx, owner, state); err != nil {
					return err //nolint:wrapcheck // the contract checks the errors of the repositories
				}
				if fail {
					return errFailure
				}
				return nil
			})
		}

		require.ErrorIs(t, work(true), errFailure)
		_, err := repos.Imports.Get(t.Context(), owner, sessionID)
		require.ErrorIs(t, err, history.ErrImportNotFound)
		assertNothingWritten(t, repos, owner, sessionID)

		require.NoError(t, work(false))
		require.NoError(t, work(false))
		got, err := repos.Imports.Get(t.Context(), owner, sessionID)
		require.NoError(t, err)
		assert.Equal(t, state, got)
		page, _, err := repos.Items.ListPage(t.Context(), owner, sessionID, 0, 10)
		require.NoError(t, err)
		assert.Len(t, page, 1)
	})

	t.Run("undoes the item when the work panics", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)

		assert.Panics(t, func() {
			_ = repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
				require.NoError(t, writeItemAndEvent(ctx, tx, owner, itemtest.Text(sessionID, "lost"), &hubloov1.Event{}))
				panic(errFailure)
			})
		})

		assertNothingWritten(t, repos, owner, sessionID)
	})

	t.Run("undoes the item when appending its event fails", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)

		err := repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
			require.NoError(t, tx.Items().Upsert(ctx, owner, itemtest.Text(sessionID, "lost")))
			_, err := tx.Events().Append(ctx, "usr_01jzzzzzzzzzzzzzzzzzzzzzzz", &hubloov1.Event{})
			return err //nolint:wrapcheck // the contract checks the errors of the repositories
		})

		require.ErrorIs(t, err, user.ErrNotFound)
		assertNothingWritten(t, repos, owner, sessionID)
	})

	t.Run("retries a failed unit of work with the same records", func(t *testing.T) {
		repos, owner, _ := setUp(t, open)
		s := sessiontest.Full()
		it := itemtest.Text("", "kept at last")
		e := &hubloov1.Event{}
		work := func(fail bool) error {
			return repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
				if err := tx.Sessions().Create(ctx, owner, s); err != nil {
					return err //nolint:wrapcheck // the contract checks the errors of the repositories
				}
				s.Title = "Renamed"
				if err := tx.Sessions().Update(ctx, owner, s); err != nil {
					return err //nolint:wrapcheck // the contract checks the errors of the repositories
				}
				it.SessionId = s.GetId()
				if err := writeItemAndEvent(ctx, tx, owner, it, e); err != nil {
					return err
				}
				if fail {
					return errFailure
				}
				return nil
			})
		}

		require.ErrorIs(t, work(true), errFailure)
		assert.Empty(t, s.GetId())
		assert.Nil(t, s.GetCreateTime())
		assert.Nil(t, s.GetUpdateTime())
		assert.Empty(t, it.GetId())
		assert.Zero(t, it.GetPosition())
		assert.Nil(t, it.GetCreateTime())
		assert.Zero(t, e.GetSeq())
		assert.Nil(t, e.GetTime())

		require.NoError(t, work(false))
		got, err := repos.Items.Get(t.Context(), owner, it.GetId())
		require.NoError(t, err)
		itemtest.Equal(t, it, got)
		assert.Equal(t, int64(1), it.GetPosition())
		assert.Equal(t, int64(1), e.GetSeq())
	})

	t.Run("refuses a unit of work inside another", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)
		start := time.Now()

		err := repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
			require.NoError(t, tx.Items().Upsert(ctx, owner, itemtest.Text(sessionID, "outer")))
			return repos.Store.WithTx(ctx, func(context.Context, store.Tx) error { return nil })
		})

		require.ErrorIs(t, err, store.ErrNested)
		assert.Less(t, time.Since(start), time.Second)
		assertNothingWritten(t, repos, owner, sessionID)
	})

	t.Run("refuses the repositories outside the unit of work inside it", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)
		start := time.Now()

		err := repos.Store.WithTx(t.Context(), func(ctx context.Context, _ store.Tx) error {
			_, err := repos.Users.Create(ctx, "other")
			require.ErrorIs(t, err, store.ErrNested)
			require.ErrorIs(t, repos.Sessions.Create(ctx, owner, sessiontest.Full()), store.ErrNested)
			require.ErrorIs(t, repos.Items.Upsert(ctx, owner, itemtest.Text(sessionID, "x")), store.ErrNested)
			_, err = repos.Events.Append(ctx, owner, &hubloov1.Event{})
			require.ErrorIs(t, err, store.ErrNested)
			require.ErrorIs(t, repos.Imports.Put(ctx, owner, history.ImportState{SessionID: sessionID}), store.ErrNested)
			return nil
		})

		require.NoError(t, err)
		assert.Less(t, time.Since(start), time.Second)
	})

	t.Run("numbers the events of concurrent units of work without a gap", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)
		const units = 10
		errs := make([]error, units)
		var wg sync.WaitGroup
		for i := range units {
			wg.Go(func() {
				errs[i] = repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
					return writeItemAndEvent(ctx, tx, owner, itemtest.Text(sessionID, "x"), &hubloov1.Event{})
				})
			})
		}
		wg.Wait()

		require.NoError(t, errors.Join(errs...))
		events, err := repos.Events.After(t.Context(), owner, 0, 0)
		require.NoError(t, err)
		require.Len(t, events, units)
		for i, e := range events {
			assert.Equal(t, int64(i+1), e.GetSeq())
		}
	})

	t.Run("reads the events of the sessions it deletes as their deletion, keeping their sequences", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)
		child, kept := sessiontest.Full(), sessiontest.Full()
		child.ParentSessionId = sessionID
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, child))
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, kept))
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		// The deletion of a session of the user hides nothing of another user, whatever it names.
		theirs := eventtest.SessionChanged(sessionID)
		_, err = repos.Events.Append(t.Context(), other.ID, theirs)
		require.NoError(t, err)
		appended := []*hubloov1.Event{
			eventtest.SessionChanged(sessionID), eventtest.ItemChanged(child.GetId(), "itm_1"),
			eventtest.ItemChanged(kept.GetId(), "itm_2"), eventtest.ItemChanged(sessionID, "itm_3"),
		}
		for _, e := range appended {
			_, err := repos.Events.Append(t.Context(), owner, e)
			require.NoError(t, err)
		}
		hidden := []*hubloov1.Event{
			at(event.Deleted(sessionID), appended[0]), at(event.Deleted(child.GetId()), appended[1]),
			appended[2], at(event.Deleted(sessionID), appended[3]),
		}

		var journaled []*hubloov1.Event
		err = repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
			ids, err := tx.Sessions().Delete(ctx, owner, sessionID)
			if err != nil {
				return err //nolint:wrapcheck // the contract checks the errors of the repositories
			}
			for _, id := range ids {
				e := event.Deleted(id)
				if _, err := tx.Events().Append(ctx, owner, e); err != nil {
					return err //nolint:wrapcheck // the contract checks the errors of the repositories
				}
				journaled = append(journaled, e)
			}
			inside, err := tx.Events().After(ctx, owner, 0, 0)
			require.NoError(t, err)
			assertEvents(t, append(slices.Clone(hidden), journaled...), inside)
			return nil
		})

		require.NoError(t, err)
		require.Len(t, journaled, 2)
		events, err := repos.Events.After(t.Context(), owner, 0, 0)
		require.NoError(t, err)
		assertEvents(t, append(hidden, journaled...), events)
		seen, err := repos.Events.After(t.Context(), other.ID, 0, 0)
		require.NoError(t, err)
		require.Len(t, seen, 1)
		eventtest.Equal(t, theirs, seen[0])
	})

	t.Run("sees its own writes before they are kept", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)

		err := repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
			s := sessiontest.Full()
			require.NoError(t, tx.Sessions().Create(ctx, owner, s))
			got, err := tx.Sessions().Get(ctx, owner, s.GetId())
			require.NoError(t, err)
			sessiontest.Equal(t, s, got)
			it := itemtest.Text(s.GetId(), "first")
			require.NoError(t, tx.Items().Upsert(ctx, owner, it))
			page, _, err := tx.Items().ListPage(ctx, owner, s.GetId(), 0, 10)
			require.NoError(t, err)
			assert.Len(t, page, 1)
			_, err = tx.Events().Append(ctx, owner, &hubloov1.Event{})
			require.NoError(t, err)
			cursor, err := tx.Events().Cursor(ctx, owner)
			require.NoError(t, err)
			assert.Equal(t, int64(1), cursor)
			return nil
		})

		require.NoError(t, err)
		sessions, err := repos.Sessions.List(t.Context(), owner, true)
		require.NoError(t, err)
		assert.Len(t, sessions, 2)
		assert.Contains(t, []string{sessions[0].GetId(), sessions[1].GetId()}, sessionID)
	})

	t.Run("moves read cursors and records commands with the rest of the work", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)
		work := func(fail bool) error {
			return repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
				if err := tx.ReadCursors().Wrote(ctx, owner, sessionID, 1); err != nil {
					return err //nolint:wrapcheck // the contract checks the errors of the repositories
				}
				fresh, _, err := tx.Commands().Record(ctx, owner, sessionID, "cmd_1", "done")
				if err != nil {
					return err //nolint:wrapcheck // the contract checks the errors of the repositories
				}
				assert.True(t, fresh)
				if fail {
					return errFailure
				}
				return nil
			})
		}

		require.ErrorIs(t, work(true), errFailure)
		got, err := repos.Sessions.Get(t.Context(), owner, sessionID)
		require.NoError(t, err)
		assert.False(t, got.GetUnread())

		require.NoError(t, work(false))
		got, err = repos.Sessions.Get(t.Context(), owner, sessionID)
		require.NoError(t, err)
		assert.True(t, got.GetUnread())
		err = repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
			fresh, result, err := tx.Commands().Record(ctx, owner, sessionID, "cmd_1", "again")
			assert.False(t, fresh)
			assert.Equal(t, "done", result)
			if err != nil {
				return err //nolint:wrapcheck // the contract checks the errors of the repositories
			}
			return tx.Commands().Forget(ctx, owner, sessionID, "cmd_1") //nolint:wrapcheck // the contract checks the errors of the repositories
		})
		require.NoError(t, err)
	})

	t.Run("keeps the cards with the rest of the work", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)
		work := func(fail bool) error {
			return repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
				err := tx.Cards().Put(ctx, owner, card.Record{SessionID: sessionID, CardID: "crd_1", ItemID: "itm_1", State: hubloov1.CardState_CARD_STATE_SHOWN})
				if err != nil {
					return err //nolint:wrapcheck // the contract checks the errors of the repositories
				}
				if fail {
					return errFailure
				}
				return nil
			})
		}
		read := func() error {
			return repos.Store.Read(t.Context(), func(ctx context.Context, tx store.Tx) error {
				_, err := tx.Cards().Get(ctx, owner, sessionID, "crd_1")
				return err //nolint:wrapcheck // the contract checks the errors of the repositories
			})
		}

		require.ErrorIs(t, work(true), errFailure)
		require.ErrorIs(t, read(), card.ErrCardNotFound)
		require.NoError(t, work(false))
		require.NoError(t, read())
	})

	t.Run("reads in a unit of work that refuses to write", func(t *testing.T) {
		repos, owner, sessionID := setUp(t, open)
		require.NoError(t, repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
			return writeItemAndEvent(ctx, tx, owner, itemtest.Text(sessionID, "kept"), &hubloov1.Event{})
		}))

		err := repos.Store.Read(t.Context(), func(ctx context.Context, tx store.Tx) error {
			cursor, err := tx.Events().Cursor(ctx, owner)
			require.NoError(t, err)
			assert.Equal(t, int64(1), cursor)
			got, err := tx.Sessions().Get(ctx, owner, sessionID)
			require.NoError(t, err)
			assert.Equal(t, sessionID, got.GetId())
			require.ErrorIs(t, repos.Store.Read(ctx, func(context.Context, store.Tx) error { return nil }), store.ErrNested)
			return tx.Items().Upsert(ctx, owner, itemtest.Text(sessionID, "refused")) //nolint:wrapcheck // the contract checks the errors of the repositories
		})

		require.Error(t, err)
		page, _, err := repos.Items.ListPage(t.Context(), owner, sessionID, 0, 10)
		require.NoError(t, err)
		assert.Len(t, page, 1)
	})

	t.Run("keeps the sessions of the user apart in a unit of work too", func(t *testing.T) {
		repos, _, sessionID := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)

		err = repos.Store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
			_, err := tx.Sessions().Get(ctx, other.ID, sessionID)
			return err //nolint:wrapcheck // the contract checks the errors of the repositories
		})

		require.ErrorIs(t, err, session.ErrNotFound)
	})
}

// writeItemAndEvent adds an item and the event announcing it in a unit of work.
func writeItemAndEvent(ctx context.Context, tx store.Tx, owner string, it *hubloov1.Item, e *hubloov1.Event) error {
	if err := tx.Items().Upsert(ctx, owner, it); err != nil {
		return err //nolint:wrapcheck // the contract checks the errors of the repositories
	}
	e.Change = &hubloov1.Event_Item{Item: it}
	_, err := tx.Events().Append(ctx, owner, e)
	return err //nolint:wrapcheck // the contract checks the errors of the repositories
}

// at returns e with the sequence and time of another event.
func at(e, of *hubloov1.Event) *hubloov1.Event {
	e.Seq, e.Time = of.GetSeq(), of.GetTime()
	return e
}

// assertEvents fails the test unless the events read are those wanted, in order.
func assertEvents(t *testing.T, want, got []*hubloov1.Event) {
	t.Helper()
	require.Len(t, got, len(want))
	for i := range want {
		eventtest.Equal(t, want[i], got[i])
	}
}

func assertNothingWritten(t *testing.T, repos Repositories, owner, sessionID string) {
	t.Helper()
	page, _, err := repos.Items.ListPage(t.Context(), owner, sessionID, 0, 10)
	require.NoError(t, err)
	assert.Empty(t, page)
	cursor, err := repos.Events.Cursor(t.Context(), owner)
	require.NoError(t, err)
	assert.Zero(t, cursor)
}

func setUp(t *testing.T, open func(t *testing.T) Repositories) (Repositories, string, string) {
	t.Helper()
	repos := open(t)
	owner, err := repos.Users.EnsureDefault(t.Context())
	require.NoError(t, err)
	s := sessiontest.Full()
	require.NoError(t, repos.Sessions.Create(t.Context(), owner.ID, s))
	return repos, owner.ID, s.GetId()
}
