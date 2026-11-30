// Package eventtest is the contract every EventLog passes.
package eventtest

import (
	"errors"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/event"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/user"
)

// Repositories are the repositories the contract runs against, sharing one store.
type Repositories struct {
	Users  user.UserRepository
	Events event.EventLog
}

// Run runs the contract against the repositories open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("starts with no event", func(t *testing.T) {
		repos, owner := setUp(t, open)

		cursor, err := repos.Events.Cursor(t.Context(), owner)
		require.NoError(t, err)
		events, err := repos.Events.After(t.Context(), owner, 0, 10)
		require.NoError(t, err)

		assert.Zero(t, cursor)
		assert.Empty(t, events)
	})

	t.Run("numbers the events from one without a gap", func(t *testing.T) {
		repos, owner := setUp(t, open)

		for want := int64(1); want <= 3; want++ {
			e := SessionChanged("ses_1")
			seq, err := repos.Events.Append(t.Context(), owner, e)
			require.NoError(t, err)
			assert.Equal(t, want, seq)
			assert.Equal(t, want, e.GetSeq())
			assert.WithinDuration(t, time.Now(), e.GetTime().AsTime(), time.Minute)
		}
		cursor, err := repos.Events.Cursor(t.Context(), owner)
		require.NoError(t, err)
		assert.Equal(t, int64(3), cursor)
	})

	t.Run("replays the events after a sequence, in order", func(t *testing.T) {
		repos, owner := setUp(t, open)
		session := SessionChanged("ses_1")
		session.Time = timestamppb.New(time.Date(2026, 1, 2, 3, 4, 5, 6, time.UTC))
		item := ItemChanged("ses_1", "itm_1")
		empty := &hubloov1.Event{}
		appended := []*hubloov1.Event{session, item, empty}
		for _, e := range appended {
			_, err := repos.Events.Append(t.Context(), owner, e)
			require.NoError(t, err)
		}

		all, err := repos.Events.After(t.Context(), owner, 0, 0)
		require.NoError(t, err)
		later, err := repos.Events.After(t.Context(), owner, 1, 1)
		require.NoError(t, err)
		none, err := repos.Events.After(t.Context(), owner, 3, 10)
		require.NoError(t, err)

		require.Len(t, all, 3)
		for i := range appended {
			Equal(t, appended[i], all[i])
		}
		require.Len(t, later, 1)
		Equal(t, item, later[0])
		assert.Empty(t, none)
	})

	t.Run("returns at most the default limit", func(t *testing.T) {
		repos, owner := setUp(t, open)
		for range event.DefaultLimit + 1 {
			_, err := repos.Events.Append(t.Context(), owner, SessionChanged("ses_1"))
			require.NoError(t, err)
		}

		events, err := repos.Events.After(t.Context(), owner, 0, 0)

		require.NoError(t, err)
		assert.Len(t, events, event.DefaultLimit)
	})

	t.Run("never gives two concurrent events the same sequence", func(t *testing.T) {
		repos, owner := setUp(t, open)
		const writers = 20
		seqs := make([]int64, writers)
		errs := make([]error, writers)
		var wg sync.WaitGroup
		for i := range writers {
			wg.Go(func() { seqs[i], errs[i] = repos.Events.Append(t.Context(), owner, SessionChanged("ses_1")) })
		}
		wg.Wait()

		require.NoError(t, errors.Join(errs...))
		slices.Sort(seqs)
		for i, seq := range seqs {
			assert.Equal(t, int64(i+1), seq)
		}
	})

	t.Run("refuses an event of an unknown user", func(t *testing.T) {
		repos, _ := setUp(t, open)

		_, err := repos.Events.Append(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz", SessionChanged("ses_1"))

		require.ErrorIs(t, err, user.ErrNotFound)
	})

	t.Run("numbers and shows the events of each user on their own", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		_, err = repos.Events.Append(t.Context(), owner, SessionChanged("ses_mine"))
		require.NoError(t, err)
		_, err = repos.Events.Append(t.Context(), owner, SessionChanged("ses_mine"))
		require.NoError(t, err)

		theirs := SessionChanged("ses_theirs")
		seq, err := repos.Events.Append(t.Context(), other.ID, theirs)
		require.NoError(t, err)
		seen, err := repos.Events.After(t.Context(), other.ID, 0, 10)
		require.NoError(t, err)
		cursor, err := repos.Events.Cursor(t.Context(), other.ID)
		require.NoError(t, err)
		mine, err := repos.Events.After(t.Context(), owner, 0, 10)
		require.NoError(t, err)

		assert.Equal(t, int64(1), seq)
		require.Len(t, seen, 1)
		Equal(t, theirs, seen[0])
		assert.Equal(t, int64(1), cursor)
		require.Len(t, mine, 2)
		for _, e := range mine {
			assert.Equal(t, "ses_mine", e.GetSession().GetId())
		}
	})

	t.Run("erases the events of a session, keeping their sequences", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		for _, e := range []*hubloov1.Event{
			SessionChanged("ses_gone"), ItemChanged("ses_kept", "itm_1"), ItemChanged("ses_gone", "itm_2"),
		} {
			_, err := repos.Events.Append(t.Context(), owner, e)
			require.NoError(t, err)
		}
		theirs := SessionChanged("ses_gone")
		_, err = repos.Events.Append(t.Context(), other.ID, theirs)
		require.NoError(t, err)

		require.NoError(t, repos.Events.Erase(t.Context(), owner, "ses_gone"))

		mine, err := repos.Events.After(t.Context(), owner, 0, 10)
		require.NoError(t, err)
		require.Len(t, mine, 3)
		assert.Equal(t, []int64{1, 2, 3}, seqs(mine))
		for _, i := range []int{0, 2} {
			assert.True(t, proto.Equal(event.Deleted("ses_gone").GetSession(), mine[i].GetSession()), "event %d", i+1)
			assert.NotNil(t, mine[i].GetTime())
		}
		assert.Equal(t, "itm_1", mine[1].GetItem().GetId())
		seen, err := repos.Events.After(t.Context(), other.ID, 0, 10)
		require.NoError(t, err)
		require.Len(t, seen, 1)
		Equal(t, theirs, seen[0])
	})

	t.Run("numbers the interleaved events of two users from one each", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		for _, userID := range []string{owner, other.ID, owner, other.ID, other.ID, owner, other.ID} {
			_, err := repos.Events.Append(t.Context(), userID, SessionChanged("ses_1"))
			require.NoError(t, err)
		}

		mine, err := repos.Events.After(t.Context(), owner, 0, 10)
		require.NoError(t, err)
		theirs, err := repos.Events.After(t.Context(), other.ID, 0, 10)
		require.NoError(t, err)

		assert.Equal(t, []int64{1, 2, 3}, seqs(mine))
		assert.Equal(t, []int64{1, 2, 3, 4}, seqs(theirs))
	})
}

func seqs(events []*hubloov1.Event) []int64 {
	out := make([]int64, 0, len(events))
	for _, e := range events {
		out = append(out, e.GetSeq())
	}
	return out
}

// SessionChanged returns a new event of a change of a session.
func SessionChanged(sessionID string) *hubloov1.Event {
	return &hubloov1.Event{Change: &hubloov1.Event_Session{Session: &hubloov1.Session{
		Id: sessionID, Title: "Fix the login", State: hubloov1.SessionState_SESSION_STATE_WORKING,
	}}}
}

// ItemChanged returns a new event of a change of an item.
func ItemChanged(sessionID, itemID string) *hubloov1.Event {
	return &hubloov1.Event{Change: &hubloov1.Event_Item{Item: &hubloov1.Item{
		Id: itemID, SessionId: sessionID, Position: 1,
		Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "done"}},
	}}}
}

// Equal fails the test when two events differ.
func Equal(t *testing.T, want, got *hubloov1.Event) {
	t.Helper()
	assert.True(t, proto.Equal(want, got), "want %v\ngot  %v", want, got)
}

func setUp(t *testing.T, open func(t *testing.T) Repositories) (Repositories, string) {
	t.Helper()
	repos := open(t)
	owner, err := repos.Users.EnsureDefault(t.Context())
	require.NoError(t, err)
	return repos, owner.ID
}
