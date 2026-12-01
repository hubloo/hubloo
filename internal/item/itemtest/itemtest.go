// Package itemtest is the contract every ItemRepository passes.
package itemtest

import (
	"strconv"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Repositories are the repositories the contract runs against, sharing one store.
type Repositories struct {
	Users    user.UserRepository
	Sessions session.SessionRepository
	Items    item.ItemRepository
}

// fixture is a set of repositories with a user and a session of that user.
type fixture struct {
	Repositories
	owner   string
	session string
}

// Run runs the contract against the repositories open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("adds items one after the other", func(t *testing.T) {
		f := setUp(t, open)

		first, second := Text(f.session, "one"), Text(f.session, "two")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, first))
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, second))
		got, err := f.Items.Get(t.Context(), f.owner, second.GetId())
		require.NoError(t, err)

		assert.True(t, id.HasPrefix(first.GetId(), "itm"))
		assert.Equal(t, int64(1), first.GetPosition())
		assert.Equal(t, int64(2), second.GetPosition())
		assert.WithinDuration(t, time.Now(), second.GetCreateTime().AsTime(), time.Minute)
		Equal(t, second, got)
	})

	t.Run("numbers the items of each session on their own", func(t *testing.T) {
		f := setUp(t, open)
		other := newSession(t, f.Repositories, f.owner)
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, Text(f.session, "one")))

		it := Text(other, "first of the other")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))

		assert.Equal(t, int64(1), it.GetPosition())
	})

	t.Run("keeps the creation time it is given", func(t *testing.T) {
		f := setUp(t, open)
		it := Text(f.session, "imported")
		it.CreateTime = timestamppb.New(time.Date(2026, 1, 2, 3, 4, 5, 6, time.UTC))
		it.AgentId = "agent-1"

		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))
		got, err := f.Items.Get(t.Context(), f.owner, it.GetId())

		require.NoError(t, err)
		Equal(t, it, got)
	})

	t.Run("answers the same for a free identifier and one of another user", func(t *testing.T) {
		f := setUp(t, open)
		other, err := f.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		theirs := Text(newSession(t, f.Repositories, other.ID), "theirs")
		require.NoError(t, f.Items.Upsert(t.Context(), other.ID, theirs))

		taken := Text(f.session, "x")
		taken.Id = theirs.GetId()
		free := Text(f.session, "x")
		free.Id = mustID(t)

		require.ErrorIs(t, f.Items.Upsert(t.Context(), f.owner, taken), item.ErrNotFound)
		require.ErrorIs(t, f.Items.Upsert(t.Context(), f.owner, free), item.ErrNotFound)
		page, _, err := f.Items.ListPage(t.Context(), f.owner, f.session, 0, 10)
		require.NoError(t, err)
		assert.Empty(t, page)
	})

	t.Run("changes the content of a known item and keeps the rest", func(t *testing.T) {
		f := setUp(t, open)
		it := Text(f.session, "partial")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, Text(f.session, "next")))
		changed := &hubloov1.Item{
			Id: it.GetId(), SessionId: f.session, CreateTime: timestamppb.Now(),
			Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
				ToolUseId: "tu_1", Name: "Bash", Status: hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED,
			}},
		}

		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, changed))
		got, err := f.Items.Get(t.Context(), f.owner, it.GetId())

		require.NoError(t, err)
		assert.Equal(t, it.GetPosition(), changed.GetPosition())
		assert.Equal(t, it.GetCreateTime().AsTime(), changed.GetCreateTime().AsTime())
		Equal(t, changed, got)
	})

	t.Run("refuses an item of an unknown session", func(t *testing.T) {
		f := setUp(t, open)

		err := f.Items.Upsert(t.Context(), f.owner, Text("ses_01jzzzzzzzzzzzzzzzzzzzzzzz", "x"))

		require.ErrorIs(t, err, session.ErrNotFound)
	})

	t.Run("refuses to move an item to another session", func(t *testing.T) {
		f := setUp(t, open)
		it := Text(f.session, "here")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))
		moved := proto.CloneOf(it)
		moved.SessionId = newSession(t, f.Repositories, f.owner)

		err := f.Items.Upsert(t.Context(), f.owner, moved)

		require.ErrorIs(t, err, item.ErrNotFound)
	})

	t.Run("does not find an unknown item", func(t *testing.T) {
		f := setUp(t, open)

		_, err := f.Items.Get(t.Context(), f.owner, mustID(t))

		require.ErrorIs(t, err, item.ErrNotFound)
	})

	t.Run("pages the items from the most recent ones, oldest first", func(t *testing.T) {
		f := setUp(t, open)
		var all []*hubloov1.Item
		for i := range 5 {
			it := Text(f.session, strconv.Itoa(i))
			require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))
			all = append(all, it)
		}

		last, more, err := f.Items.ListPage(t.Context(), f.owner, f.session, 0, 2)
		require.NoError(t, err)
		assert.True(t, more)
		assert.Equal(t, ids(all[3:]), ids(last))
		Equal(t, all[3], last[0])

		middle, more, err := f.Items.ListPage(t.Context(), f.owner, f.session, last[0].GetPosition(), 2)
		require.NoError(t, err)
		assert.True(t, more)
		assert.Equal(t, ids(all[1:3]), ids(middle))

		first, more, err := f.Items.ListPage(t.Context(), f.owner, f.session, middle[0].GetPosition(), 2)
		require.NoError(t, err)
		assert.False(t, more)
		assert.Equal(t, ids(all[:1]), ids(first))

		everything, more, err := f.Items.ListPage(t.Context(), f.owner, f.session, 0, 0)
		require.NoError(t, err)
		assert.False(t, more)
		assert.Equal(t, ids(all), ids(everything))

		exact, more, err := f.Items.ListPage(t.Context(), f.owner, f.session, 0, 5)
		require.NoError(t, err)
		assert.False(t, more)
		assert.Len(t, exact, 5)
	})

	t.Run("caps the size of a page", func(t *testing.T) {
		f := setUp(t, open)
		for range item.MaxPageLimit + 1 {
			require.NoError(t, f.Items.Upsert(t.Context(), f.owner, Text(f.session, "x")))
		}

		page, more, err := f.Items.ListPage(t.Context(), f.owner, f.session, 0, item.MaxPageLimit+100)
		require.NoError(t, err)
		assert.True(t, more)
		assert.Len(t, page, item.MaxPageLimit)

		page, more, err = f.Items.ListPage(t.Context(), f.owner, f.session, 0, 0)
		require.NoError(t, err)
		assert.True(t, more)
		assert.Len(t, page, item.DefaultPageLimit)
	})

	t.Run("pages nothing in an empty session", func(t *testing.T) {
		f := setUp(t, open)

		page, more, err := f.Items.ListPage(t.Context(), f.owner, f.session, 0, 10)

		require.NoError(t, err)
		assert.False(t, more)
		assert.Empty(t, page)
	})

	t.Run("does not page an unknown session", func(t *testing.T) {
		f := setUp(t, open)

		_, _, err := f.Items.ListPage(t.Context(), f.owner, "ses_01jzzzzzzzzzzzzzzzzzzzzzzz", 0, 10)

		require.ErrorIs(t, err, session.ErrNotFound)
		_, _, err = f.Items.ListAgentPage(t.Context(), f.owner, "ses_01jzzzzzzzzzzzzzzzzzzzzzzz", "", 0, 10)
		require.ErrorIs(t, err, session.ErrNotFound)
	})

	t.Run("pages the items of one agent past those of the others", func(t *testing.T) {
		f := setUp(t, open)
		// As an import stores them: the session's own agent first, then a long run of a sub-agent.
		var main, sub []*hubloov1.Item
		for i := range 3 {
			it := Text(f.session, "main "+strconv.Itoa(i))
			require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))
			main = append(main, it)
		}
		for i := range 7 {
			it := Agent(f.session, "toolu_1", "sub "+strconv.Itoa(i))
			require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))
			sub = append(sub, it)
		}
		other := Agent(f.session, "toolu_2", "other")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, other))

		last, more, err := f.Items.ListAgentPage(t.Context(), f.owner, f.session, "", 0, 2)
		require.NoError(t, err)
		assert.True(t, more)
		assert.Equal(t, ids(main[1:]), ids(last))
		Equal(t, main[1], last[0])
		first, more, err := f.Items.ListAgentPage(t.Context(), f.owner, f.session, "", last[0].GetPosition(), 2)
		require.NoError(t, err)
		assert.False(t, more, "the items of the sub-agents after them do not count")
		assert.Equal(t, ids(main[:1]), ids(first))
		exact, more, err := f.Items.ListAgentPage(t.Context(), f.owner, f.session, "", 0, 3)
		require.NoError(t, err)
		assert.False(t, more)
		assert.Equal(t, ids(main), ids(exact))

		newest, more, err := f.Items.ListAgentPage(t.Context(), f.owner, f.session, "toolu_1", 0, 4)
		require.NoError(t, err)
		assert.True(t, more)
		assert.Equal(t, ids(sub[3:]), ids(newest))
		oldest, more, err := f.Items.ListAgentPage(t.Context(), f.owner, f.session, "toolu_1", newest[0].GetPosition(), 4)
		require.NoError(t, err)
		assert.False(t, more, "the items of the session's own agent before them do not count")
		assert.Equal(t, ids(sub[:3]), ids(oldest))

		alone, more, err := f.Items.ListAgentPage(t.Context(), f.owner, f.session, "toolu_2", 0, 0)
		require.NoError(t, err)
		assert.False(t, more)
		assert.Equal(t, []string{other.GetId()}, ids(alone))
		none, more, err := f.Items.ListAgentPage(t.Context(), f.owner, f.session, "toolu_9", 0, 0)
		require.NoError(t, err)
		assert.False(t, more)
		assert.Empty(t, none)
		all, _, err := f.Items.ListPage(t.Context(), f.owner, f.session, 0, 0)
		require.NoError(t, err)
		assert.Len(t, all, 11, "a page of every agent still holds them all")
	})

	t.Run("keeps an item with its agent when it changes", func(t *testing.T) {
		f := setUp(t, open)
		it := Agent(f.session, "toolu_1", "draft")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))

		it.Content = &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "final"}}
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))

		page, _, err := f.Items.ListAgentPage(t.Context(), f.owner, f.session, "toolu_1", 0, 0)
		require.NoError(t, err)
		require.Len(t, page, 1)
		Equal(t, it, page[0])
		main, _, err := f.Items.ListAgentPage(t.Context(), f.owner, f.session, "", 0, 0)
		require.NoError(t, err)
		assert.Empty(t, main)
	})

	t.Run("pages the items of an agent from those not cleared", func(t *testing.T) {
		f := setUp(t, open)
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, Agent(f.session, "toolu_1", "gone")))
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, Text(f.session, "gone")))

		require.NoError(t, f.Items.Clear(t.Context(), f.owner, f.session))
		next := Agent(f.session, "toolu_1", "next")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, next))

		page, more, err := f.Items.ListAgentPage(t.Context(), f.owner, f.session, "toolu_1", 0, 10)
		require.NoError(t, err)
		assert.False(t, more)
		assert.Equal(t, []string{next.GetId()}, ids(page))
		main, more, err := f.Items.ListAgentPage(t.Context(), f.owner, f.session, "", 0, 10)
		require.NoError(t, err)
		assert.False(t, more)
		assert.Empty(t, main)
	})

	t.Run("clears the items of a session and numbers the next after them", func(t *testing.T) {
		f := setUp(t, open)
		other := newSession(t, f.Repositories, f.owner)
		gone := Text(f.session, "gone")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, gone))
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, Text(f.session, "gone too")))
		kept := Text(other, "kept")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, kept))

		require.NoError(t, f.Items.Clear(t.Context(), f.owner, f.session))
		next := Text(f.session, "next")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, next))

		page, _, err := f.Items.ListPage(t.Context(), f.owner, f.session, 0, 10)
		require.NoError(t, err)
		assert.Equal(t, []string{next.GetId()}, ids(page))
		assert.Equal(t, int64(3), next.GetPosition())
		_, err = f.Items.Get(t.Context(), f.owner, gone.GetId())
		require.ErrorIs(t, err, item.ErrNotFound)
		_, err = f.Items.Get(t.Context(), f.owner, kept.GetId())
		require.NoError(t, err)
	})

	t.Run("deletes the items of a session deleted", func(t *testing.T) {
		f := setUp(t, open)
		other := newSession(t, f.Repositories, f.owner)
		gone := Text(f.session, "gone")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, gone))
		kept := Text(other, "kept")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, kept))

		_, err := f.Sessions.Delete(t.Context(), f.owner, f.session)
		require.NoError(t, err)

		_, err = f.Items.Get(t.Context(), f.owner, gone.GetId())
		require.ErrorIs(t, err, item.ErrNotFound)
		_, _, err = f.Items.ListPage(t.Context(), f.owner, f.session, 0, 10)
		require.ErrorIs(t, err, session.ErrNotFound)
		_, err = f.Items.Get(t.Context(), f.owner, kept.GetId())
		require.NoError(t, err)
	})

	t.Run("clears nothing of another user", func(t *testing.T) {
		f := setUp(t, open)
		other, err := f.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		it := Text(f.session, "mine")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))

		require.ErrorIs(t, f.Items.Clear(t.Context(), other.ID, f.session), session.ErrNotFound)
		require.ErrorIs(t, f.Items.Clear(t.Context(), f.owner, "ses_01jzzzzzzzzzzzzzzzzzzzzzzz"), session.ErrNotFound)

		_, err = f.Items.Get(t.Context(), f.owner, it.GetId())
		require.NoError(t, err)
	})

	t.Run("never shows a user the items of another", func(t *testing.T) {
		f := setUp(t, open)
		other, err := f.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		theirSession := newSession(t, f.Repositories, other.ID)
		it := Text(f.session, "private")
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))

		_, err = f.Items.Get(t.Context(), other.ID, it.GetId())
		require.ErrorIs(t, err, item.ErrNotFound)
		_, _, err = f.Items.ListPage(t.Context(), other.ID, f.session, 0, 10)
		require.ErrorIs(t, err, session.ErrNotFound)
		_, _, err = f.Items.ListAgentPage(t.Context(), other.ID, f.session, "", 0, 10)
		require.ErrorIs(t, err, session.ErrNotFound)
		require.ErrorIs(t, f.Items.Upsert(t.Context(), other.ID, Text(f.session, "intrusion")), session.ErrNotFound)
		overwrite := proto.CloneOf(it)
		overwrite.Content = &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "overwritten"}}
		require.ErrorIs(t, f.Items.Upsert(t.Context(), other.ID, overwrite), item.ErrNotFound)
		overwrite.SessionId = theirSession
		require.ErrorIs(t, f.Items.Upsert(t.Context(), other.ID, overwrite), item.ErrNotFound)

		got, err := f.Items.Get(t.Context(), f.owner, it.GetId())
		require.NoError(t, err)
		Equal(t, it, got)
		theirs, _, err := f.Items.ListPage(t.Context(), other.ID, theirSession, 0, 10)
		require.NoError(t, err)
		assert.Empty(t, theirs)
	})
}

// Text returns a new message of the agent in a session.
func Text(sessionID, text string) *hubloov1.Item {
	return &hubloov1.Item{
		SessionId: sessionID,
		Content:   &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: text}},
	}
}

// Agent returns a new message of the sub-agent agentID in a session.
func Agent(sessionID, agentID, text string) *hubloov1.Item {
	it := Text(sessionID, text)
	it.AgentId = agentID
	return it
}

// Equal fails the test when two items differ.
func Equal(t *testing.T, want, got *hubloov1.Item) {
	t.Helper()
	assert.True(t, proto.Equal(want, got), "want %v\ngot  %v", want, got)
}

func setUp(t *testing.T, open func(t *testing.T) Repositories) fixture {
	t.Helper()
	repos := open(t)
	owner, err := repos.Users.EnsureDefault(t.Context())
	require.NoError(t, err)
	return fixture{Repositories: repos, owner: owner.ID, session: newSession(t, repos, owner.ID)}
}

func newSession(t *testing.T, repos Repositories, userID string) string {
	t.Helper()
	s := sessiontest.Full()
	require.NoError(t, repos.Sessions.Create(t.Context(), userID, s))
	return s.GetId()
}

func mustID(t *testing.T) string {
	t.Helper()
	itemID, err := id.New("itm")
	require.NoError(t, err)
	return itemID
}

func ids(items []*hubloov1.Item) []string {
	out := make([]string, 0, len(items))
	for _, it := range items {
		out = append(out, it.GetId())
	}
	return out
}
