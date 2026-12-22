// Package sessiontest is the contract every SessionRepository passes.
package sessiontest

import (
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Repositories are the repositories the contract runs against, sharing one store.
type Repositories struct {
	Users       user.UserRepository
	Sessions    session.SessionRepository
	ReadCursors session.ReadCursorRepository
}

// Run runs the contract against the repositories open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("creates a session and gets it back", func(t *testing.T) {
		repos, owner := setUp(t, open)
		s := Full()

		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		got, err := repos.Sessions.Get(t.Context(), owner, s.GetId())

		require.NoError(t, err)
		assert.True(t, id.HasPrefix(s.GetId(), "ses"))
		assert.WithinDuration(t, time.Now(), s.GetCreateTime().AsTime(), time.Minute)
		assert.Equal(t, s.GetCreateTime().AsTime(), s.GetUpdateTime().AsTime())
		Equal(t, s, got)
	})

	t.Run("keeps what the session already has", func(t *testing.T) {
		repos, owner := setUp(t, open)
		created := timestamppb.New(time.Date(2026, 1, 2, 3, 4, 5, 6, time.UTC))
		s := &hubloov1.Session{CreateTime: created, Kind: "claude_code"}

		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		got, err := repos.Sessions.Get(t.Context(), owner, s.GetId())

		require.NoError(t, err)
		Equal(t, s, got)
		assert.Equal(t, created.AsTime(), got.GetUpdateTime().AsTime())
		assert.NotNil(t, got.GetSettings())
		assert.Empty(t, got.GetPendingPermissions())
	})

	t.Run("keeps a session the service archived on its own", func(t *testing.T) {
		repos, owner := setUp(t, open)
		s := Full()
		s.Archived, s.ArchivedAutomatically = true, true

		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		got, err := repos.Sessions.Get(t.Context(), owner, s.GetId())

		require.NoError(t, err)
		Equal(t, s, got)
		assert.True(t, got.GetArchivedAutomatically())
	})

	t.Run("keeps where the agent of a session works", func(t *testing.T) {
		repos, owner := setUp(t, open)
		s := Full()
		s.Worksite = &hubloov1.Worksite{
			Provider: "colony", Name: "ses-one", Repository: "acme/shop", Dir: "/colony/envs/ses-one",
			Branch: "hubloo/ses-one",
		}
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		got, err := repos.Sessions.Get(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		Equal(t, s, got)

		s.Worksite.Released, s.Worksite.Kept, s.Worksite.Branch = true, "UNPUSHED_WORK", "feat/login"
		require.NoError(t, repos.Sessions.Update(t.Context(), owner, s))
		got, err = repos.Sessions.Get(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		Equal(t, s, got)

		s.Worksite = nil
		require.NoError(t, repos.Sessions.Update(t.Context(), owner, s))
		got, err = repos.Sessions.Get(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		assert.Nil(t, got.GetWorksite(), "a session working in its folder has none")
	})

	t.Run("keeps what the agent of a chat of a task started on", func(t *testing.T) {
		repos, owner := setUp(t, open)
		s := Full()
		s.TaskId, s.TaskRole = "tsk_1", hubloov1.TaskRole_TASK_ROLE_CHAT
		s.TaskStart = hubloov1.TaskStart_TASK_START_INTENTION
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		got, err := repos.Sessions.Get(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		Equal(t, s, got)
		assert.Equal(t, hubloov1.TaskStart_TASK_START_INTENTION, got.GetTaskStart())

		s.TaskStart = hubloov1.TaskStart_TASK_START_UNSPECIFIED
		require.NoError(t, repos.Sessions.Update(t.Context(), owner, s))
		got, err = repos.Sessions.Get(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		Equal(t, s, got)
	})

	t.Run("refuses a session that already has an identifier", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		theirs := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), other.ID, theirs))

		// Whether the identifier is taken by another user or free, the answer is the same.
		taken := Full()
		taken.Id = theirs.GetId()
		free := Full()
		free.Id = mustID(t)

		require.ErrorIs(t, repos.Sessions.Create(t.Context(), owner, taken), session.ErrIDGiven)
		require.ErrorIs(t, repos.Sessions.Create(t.Context(), owner, free), session.ErrIDGiven)
		listed, err := repos.Sessions.List(t.Context(), owner, true)
		require.NoError(t, err)
		assert.Empty(t, listed)
	})

	t.Run("refuses a session of an unknown user", func(t *testing.T) {
		repos, _ := setUp(t, open)

		err := repos.Sessions.Create(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz", Full())

		require.ErrorIs(t, err, user.ErrNotFound)
	})

	t.Run("links a sub-agent to its parent", func(t *testing.T) {
		repos, owner := setUp(t, open)
		parent := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, parent))
		child := Full()
		child.ParentSessionId = parent.GetId()

		require.NoError(t, repos.Sessions.Create(t.Context(), owner, child))
		got, err := repos.Sessions.Get(t.Context(), owner, child.GetId())

		require.NoError(t, err)
		assert.Equal(t, parent.GetId(), got.GetParentSessionId())
	})

	t.Run("keeps the session a fork came from", func(t *testing.T) {
		repos, owner := setUp(t, open)
		source := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, source))
		fork := Full()
		fork.ForkedFromSessionId = source.GetId()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, fork))
		created, err := repos.Sessions.Get(t.Context(), owner, fork.GetId())
		require.NoError(t, err)
		assert.Equal(t, source.GetId(), created.GetForkedFromSessionId())
		assert.Empty(t, created.GetParentSessionId(), "a fork is no sub-agent")

		adopted := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, adopted))
		adopted.ForkedFromSessionId = source.GetId()
		require.NoError(t, repos.Sessions.Update(t.Context(), owner, adopted))
		updated, err := repos.Sessions.Get(t.Context(), owner, adopted.GetId())
		require.NoError(t, err)
		assert.Equal(t, source.GetId(), updated.GetForkedFromSessionId())
	})

	t.Run("knows the sessions of the tasks, the latest created first", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		at := time.Now().Add(-time.Hour)
		chat := func(userID, taskID string, role hubloov1.TaskRole) *hubloov1.Session {
			at = at.Add(time.Minute)
			s := Full()
			s.TaskId, s.TaskRole, s.CreateTime = taskID, role, timestamppb.New(at)
			require.NoError(t, repos.Sessions.Create(t.Context(), userID, s))
			return s
		}
		first := chat(owner, "tsk_1", hubloov1.TaskRole_TASK_ROLE_CHAT)
		panel := chat(owner, "tsk_1", hubloov1.TaskRole_TASK_ROLE_PANEL)
		second := chat(owner, "tsk_2", hubloov1.TaskRole_TASK_ROLE_WORKER)
		deleted := chat(owner, "tsk_1", hubloov1.TaskRole_TASK_ROLE_CHAT)
		chat(owner, "", hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED)
		chat(owner, "tsk_3", hubloov1.TaskRole_TASK_ROLE_CHAT)
		chat(other.ID, "tsk_1", hubloov1.TaskRole_TASK_ROLE_CHAT)
		_, err = repos.Sessions.Delete(t.Context(), owner, deleted.GetId())
		require.NoError(t, err)
		first.Archived = true
		require.NoError(t, repos.Sessions.Update(t.Context(), owner, first))

		got, err := repos.Sessions.OfTasks(t.Context(), owner, []string{"tsk_1", "tsk_2", ""})

		require.NoError(t, err)
		assert.Equal(t, []session.TaskSession{
			{ID: second.GetId(), TaskID: "tsk_2", Role: hubloov1.TaskRole_TASK_ROLE_WORKER},
			{ID: panel.GetId(), TaskID: "tsk_1", Role: hubloov1.TaskRole_TASK_ROLE_PANEL},
			{ID: first.GetId(), TaskID: "tsk_1", Role: hubloov1.TaskRole_TASK_ROLE_CHAT},
		}, got)
		read, err := repos.Sessions.Get(t.Context(), owner, first.GetId())
		require.NoError(t, err)
		Equal(t, first, read)

		// A session leaves its task.
		first.TaskId, first.TaskRole = "", hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED
		require.NoError(t, repos.Sessions.Update(t.Context(), owner, first))
		got, err = repos.Sessions.OfTasks(t.Context(), owner, []string{"tsk_1"})
		require.NoError(t, err)
		require.Len(t, got, 1)
		assert.Equal(t, panel.GetId(), got[0].ID)
		none, err := repos.Sessions.OfTasks(t.Context(), owner, nil)
		require.NoError(t, err)
		assert.Empty(t, none)
	})

	t.Run("refuses an unknown parent", func(t *testing.T) {
		repos, owner := setUp(t, open)
		child := Full()
		child.ParentSessionId = mustID(t)

		err := repos.Sessions.Create(t.Context(), owner, child)

		require.ErrorIs(t, err, session.ErrNotFound)
	})

	t.Run("deletes a session with its sub-agents and read cursor", func(t *testing.T) {
		repos, owner := setUp(t, open)
		parent, kept := Full(), Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, parent))
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, kept))
		child, grandchild := Full(), Full()
		child.ParentSessionId = parent.GetId()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, child))
		grandchild.ParentSessionId = child.GetId()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, grandchild))
		require.NoError(t, repos.ReadCursors.Wrote(t.Context(), owner, parent.GetId(), 3))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, parent.GetId(), "claude-parent"))
		require.NoError(t, repos.Sessions.ClaimExecutorSessionID(t.Context(), owner, child.GetId(), "claude-child"))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, kept.GetId(), "claude-kept"))

		deleted, err := repos.Sessions.Delete(t.Context(), owner, parent.GetId())

		require.NoError(t, err)
		for id, want := range map[string]bool{"claude-parent": true, "claude-child": true, "claude-kept": false, "claude-x": false} {
			got, err := repos.Sessions.ConversationDeleted(t.Context(), owner, id)
			require.NoError(t, err)
			assert.Equal(t, want, got, id)
		}
		assert.ElementsMatch(t, []string{parent.GetId(), child.GetId(), grandchild.GetId()}, deleted)
		for _, id := range deleted {
			_, err := repos.Sessions.Get(t.Context(), owner, id)
			require.ErrorIs(t, err, session.ErrNotFound)
		}
		require.ErrorIs(t, repos.ReadCursors.Wrote(t.Context(), owner, parent.GetId(), 4), session.ErrNotFound)
		_, err = repos.Sessions.Get(t.Context(), owner, kept.GetId())
		require.NoError(t, err)
		listed, err := repos.Sessions.List(t.Context(), owner, true)
		require.NoError(t, err)
		assert.Equal(t, []string{kept.GetId()}, ids(listed))
		paged, _, err := repos.Sessions.ListPage(t.Context(), owner, session.Page{IncludeArchived: true})
		require.NoError(t, err)
		assert.Equal(t, []string{kept.GetId()}, ids(paged))
		versions, err := repos.Sessions.Versions(t.Context(), owner)
		require.NoError(t, err)
		require.Len(t, versions, 1)
		assert.Equal(t, kept.GetId(), versions[0].ID)
		_, err = repos.Sessions.GetByExecutorSessionID(t.Context(), owner, "claude-parent")
		require.ErrorIs(t, err, session.ErrNotFound)
		_, _, err = repos.Sessions.ExecutorSessionID(t.Context(), owner, parent.GetId())
		require.ErrorIs(t, err, session.ErrNotFound)
		require.ErrorIs(t, repos.Sessions.Update(t.Context(), owner, parent), session.ErrNotFound)
		require.ErrorIs(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, parent.GetId(), "claude-again"),
			session.ErrNotFound)
		orphan := Full()
		orphan.ParentSessionId = parent.GetId()
		require.ErrorIs(t, repos.Sessions.Create(t.Context(), owner, orphan), session.ErrNotFound)
		_, err = repos.Sessions.Delete(t.Context(), owner, parent.GetId())
		require.ErrorIs(t, err, session.ErrNotFound)
	})

	t.Run("deletes a sub-agent deleted before only once", func(t *testing.T) {
		repos, owner := setUp(t, open)
		parent, child := Full(), Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, parent))
		child.ParentSessionId = parent.GetId()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, child))
		_, err := repos.Sessions.Delete(t.Context(), owner, child.GetId())
		require.NoError(t, err)

		deleted, err := repos.Sessions.Delete(t.Context(), owner, parent.GetId())

		require.NoError(t, err)
		assert.Equal(t, []string{parent.GetId()}, deleted)
	})

	t.Run("deletes no session of another user", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		s := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))

		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, s.GetId(), "claude-mine"))
		_, err = repos.Sessions.Delete(t.Context(), other.ID, s.GetId())

		require.ErrorIs(t, err, session.ErrNotFound)
		_, err = repos.Sessions.Get(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		_, err = repos.Sessions.Delete(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		theirs, err := repos.Sessions.ConversationDeleted(t.Context(), other.ID, "claude-mine")
		require.NoError(t, err)
		assert.False(t, theirs, "a deletion is the user's own")
	})

	t.Run("does not find an unknown session", func(t *testing.T) {
		repos, owner := setUp(t, open)

		_, err := repos.Sessions.Get(t.Context(), owner, mustID(t))

		require.ErrorIs(t, err, session.ErrNotFound)
	})

	t.Run("lists the sessions most recently updated first, the archived ones when asked", func(t *testing.T) {
		repos, owner := setUp(t, open)
		older, archived, newer := Full(), Full(), Full()
		older.UpdateTime = timestamppb.New(time.Now().Add(-2 * time.Hour))
		archived.Archived = true
		archived.UpdateTime = timestamppb.New(time.Now().Add(-time.Hour))
		for _, s := range []*hubloov1.Session{older, archived, newer} {
			require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		}

		active, err := repos.Sessions.List(t.Context(), owner, false)
		require.NoError(t, err)
		all, err := repos.Sessions.List(t.Context(), owner, true)
		require.NoError(t, err)

		assert.Equal(t, []string{newer.GetId(), older.GetId()}, ids(active))
		assert.Equal(t, []string{newer.GetId(), archived.GetId(), older.GetId()}, ids(all))
		Equal(t, newer, active[0])
	})

	t.Run("lists the versions of every session by identifier", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		first, archived := Full(), Full()
		archived.Archived = true
		for _, s := range []*hubloov1.Session{first, archived} {
			require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		}
		require.NoError(t, repos.Sessions.Create(t.Context(), other.ID, Full()))

		got, err := repos.Sessions.Versions(t.Context(), owner)

		require.NoError(t, err)
		want := []session.Version{
			{ID: first.GetId(), UpdateTime: first.GetUpdateTime().AsTime()},
			{ID: archived.GetId(), UpdateTime: archived.GetUpdateTime().AsTime(), Archived: true},
		}
		slices.SortFunc(want, func(a, b session.Version) int { return strings.Compare(a.ID, b.ID) })
		require.Len(t, got, len(want))
		for i := range want {
			assert.Equal(t, want[i].ID, got[i].ID)
			assert.True(t, want[i].UpdateTime.Equal(got[i].UpdateTime), "the update time of %s", want[i].ID)
			assert.Equal(t, want[i].Archived, got[i].Archived, "whether %s is archived", want[i].ID)
		}
		none, err := repos.Sessions.Versions(t.Context(), "usr_nobody")
		require.NoError(t, err)
		assert.Empty(t, none)
	})

	t.Run("lists nothing for a user without sessions", func(t *testing.T) {
		repos, owner := setUp(t, open)

		got, err := repos.Sessions.List(t.Context(), owner, true)

		require.NoError(t, err)
		assert.Empty(t, got)
	})

	t.Run("pages the sessions in the order of the list", func(t *testing.T) {
		repos, owner := setUp(t, open)
		same := timestamppb.New(time.Now().Add(-time.Hour))
		var created []*hubloov1.Session
		for i := range 5 {
			s := Full()
			s.UpdateTime = same
			if i == 4 {
				s.Archived = true
			}
			require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
			created = append(created, s)
		}
		all, err := repos.Sessions.List(t.Context(), owner, false)
		require.NoError(t, err)

		first, more, err := repos.Sessions.ListPage(t.Context(), owner, session.Page{Limit: 3})
		require.NoError(t, err)
		assert.True(t, more)
		last := first[len(first)-1]
		second, more, err := repos.Sessions.ListPage(t.Context(), owner, session.Page{
			Limit: 3, AfterUpdateTime: last.GetUpdateTime().AsTime(), AfterID: last.GetId(),
		})
		require.NoError(t, err)
		assert.False(t, more)
		archived, more, err := repos.Sessions.ListPage(t.Context(), owner, session.Page{IncludeArchived: true})
		require.NoError(t, err)

		assert.False(t, more)
		assert.Equal(t, ids(all), append(ids(first), ids(second)...))
		assert.Len(t, all, 4)
		assert.Len(t, archived, 5)
		assert.Contains(t, ids(archived), created[4].GetId())
	})

	t.Run("pages at most the largest page", func(t *testing.T) {
		repos, owner := setUp(t, open)
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, Full()))

		got, more, err := repos.Sessions.ListPage(t.Context(), owner, session.Page{Limit: session.MaxPageLimit + 1})

		require.NoError(t, err)
		assert.False(t, more)
		assert.Len(t, got, 1)
	})

	t.Run("is unread when the agent wrote after the last read", func(t *testing.T) {
		repos, owner := setUp(t, open)
		s := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		unread := func() bool {
			got, err := repos.Sessions.Get(t.Context(), owner, s.GetId())
			require.NoError(t, err)
			listed, err := repos.Sessions.List(t.Context(), owner, true)
			require.NoError(t, err)
			require.Len(t, listed, 1)
			assert.Equal(t, got.GetUnread(), listed[0].GetUnread())
			return got.GetUnread()
		}

		assert.False(t, s.GetUnread())
		assert.False(t, unread())
		require.NoError(t, repos.ReadCursors.Wrote(t.Context(), owner, s.GetId(), 4))
		assert.True(t, unread())
		require.NoError(t, repos.ReadCursors.Read(t.Context(), owner, s.GetId(), 4))
		assert.False(t, unread())
		require.NoError(t, repos.ReadCursors.Wrote(t.Context(), owner, s.GetId(), 7))
		require.NoError(t, repos.ReadCursors.Read(t.Context(), owner, s.GetId(), 5))
		assert.True(t, unread())
		// A cursor never goes back.
		require.NoError(t, repos.ReadCursors.Read(t.Context(), owner, s.GetId(), 9))
		require.NoError(t, repos.ReadCursors.Read(t.Context(), owner, s.GetId(), 6))
		require.NoError(t, repos.ReadCursors.Wrote(t.Context(), owner, s.GetId(), 3))
		assert.False(t, unread())
	})

	t.Run("moves no cursor of a session that is not the user's", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		s := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))

		require.ErrorIs(t, repos.ReadCursors.Wrote(t.Context(), other.ID, s.GetId(), 1), session.ErrNotFound)
		require.ErrorIs(t, repos.ReadCursors.Read(t.Context(), other.ID, s.GetId(), 1), session.ErrNotFound)
		require.ErrorIs(t, repos.ReadCursors.Wrote(t.Context(), owner, mustID(t), 1), session.ErrNotFound)
		got, err := repos.Sessions.Get(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		assert.False(t, got.GetUnread())
	})

	t.Run("updates what may change and nothing else", func(t *testing.T) {
		repos, owner := setUp(t, open)
		s := Full()
		s.CreateTime = timestamppb.New(time.Now().Add(-time.Hour))
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		changed := proto.CloneOf(s)
		changed.Title = "Renamed"
		changed.State = hubloov1.SessionState_SESSION_STATE_DONE
		changed.Cwd = "/elsewhere"
		changed.Settings = &hubloov1.SessionSettings{Model: "other"}
		changed.Summary = "Fixed it"
		changed.Failure = nil
		changed.EffortPending = false
		changed.Archived = true
		changed.ArchivedAutomatically = true
		changed.PendingPermissions = nil
		changed.MachineId = "mch_other"
		changed.Kind = "codex"

		require.NoError(t, repos.Sessions.Update(t.Context(), owner, changed))
		got, err := repos.Sessions.Get(t.Context(), owner, s.GetId())

		require.NoError(t, err)
		assert.True(t, changed.GetUpdateTime().AsTime().After(s.GetUpdateTime().AsTime()))
		changed.MachineId = s.GetMachineId()
		changed.Kind = s.GetKind()
		Equal(t, changed, got)
	})

	t.Run("updates a session as of a time given", func(t *testing.T) {
		repos, owner := setUp(t, open)
		s := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		changed := proto.CloneOf(s)
		changed.Title = "Renamed"
		at := time.Date(2024, 3, 1, 12, 0, 0, 0, time.UTC)

		require.NoError(t, repos.Sessions.UpdateAt(t.Context(), owner, changed, at))
		got, err := repos.Sessions.Get(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		versions, err := repos.Sessions.Versions(t.Context(), owner)
		require.NoError(t, err)

		assert.Equal(t, at, changed.GetUpdateTime().AsTime())
		Equal(t, changed, got)
		require.Len(t, versions, 1)
		assert.True(t, versions[0].UpdateTime.Equal(at), "the fingerprint reads the time given")
		require.ErrorIs(t, repos.Sessions.UpdateAt(t.Context(), owner, &hubloov1.Session{Id: mustID(t)}, at), session.ErrNotFound)
	})

	t.Run("keeps for good whether the session was imported", func(t *testing.T) {
		repos, owner := setUp(t, open)
		s := &hubloov1.Session{Kind: "claude_code", Archived: true, Imported: true}
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		changed := proto.CloneOf(s)
		changed.Imported = false

		require.NoError(t, repos.Sessions.Update(t.Context(), owner, changed))
		got, err := repos.Sessions.Get(t.Context(), owner, s.GetId())

		require.NoError(t, err)
		assert.True(t, got.GetImported())
	})

	t.Run("does not update an unknown session", func(t *testing.T) {
		repos, owner := setUp(t, open)

		err := repos.Sessions.Update(t.Context(), owner, &hubloov1.Session{Id: mustID(t)})

		require.ErrorIs(t, err, session.ErrNotFound)
	})

	t.Run("records the executor session", func(t *testing.T) {
		repos, owner := setUp(t, open)
		s := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))

		none, _, err := repos.Sessions.ExecutorSessionID(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, s.GetId(), "claude-1"))
		recorded, started, err := repos.Sessions.ExecutorSessionID(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		found, err := repos.Sessions.GetByExecutorSessionID(t.Context(), owner, "claude-1")
		require.NoError(t, err)

		assert.Empty(t, none)
		assert.Equal(t, "claude-1", recorded)
		assert.True(t, started)
		Equal(t, s, found)
	})

	t.Run("remembers the conversation a session gave up as deleted", func(t *testing.T) {
		repos, owner := setUp(t, open)
		s := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		require.NoError(t, repos.Sessions.ClaimExecutorSessionID(t.Context(), owner, s.GetId(), "claude-1"))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, s.GetId(), "claude-1"))
		kept, err := repos.Sessions.ConversationDeleted(t.Context(), owner, "claude-1")
		require.NoError(t, err)

		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, s.GetId(), "claude-2"))
		givenUp, err := repos.Sessions.ConversationDeleted(t.Context(), owner, "claude-1")
		require.NoError(t, err)
		current, err := repos.Sessions.ConversationDeleted(t.Context(), owner, "claude-2")
		require.NoError(t, err)
		stranger, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		theirs, err := repos.Sessions.ConversationDeleted(t.Context(), stranger.ID, "claude-1")
		require.NoError(t, err)
		taken := repos.Sessions.SetExecutorSessionID(t.Context(), owner, mustID(t), "claude-3")

		assert.False(t, kept, "an identifier recorded again is kept")
		assert.True(t, givenUp)
		assert.False(t, current)
		assert.False(t, theirs, "another user never sees it")
		require.ErrorIs(t, taken, session.ErrNotFound)
	})

	t.Run("tells whether another user holds or held a conversation, and nothing else", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		third, err := repos.Users.Create(t.Context(), "third")
		require.NoError(t, err)
		claimed, started, given, deleted := Full(), Full(), Full(), Full()
		for _, s := range []*hubloov1.Session{claimed, started, given, deleted} {
			require.NoError(t, repos.Sessions.Create(t.Context(), other.ID, s))
		}
		require.NoError(t, repos.Sessions.ClaimExecutorSessionID(t.Context(), other.ID, claimed.GetId(), "claude-claimed"))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), other.ID, started.GetId(), "claude-started"))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), other.ID, given.GetId(), "claude-given"))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), other.ID, given.GetId(), "claude-now"))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), other.ID, deleted.GetId(), "claude-deleted"))
		_, err = repos.Sessions.Delete(t.Context(), other.ID, deleted.GetId())
		require.NoError(t, err)
		mine := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, mine))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, mine.GetId(), "claude-mine"))
		gone := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, gone))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, gone.GetId(), "claude-mine-deleted"))
		_, err = repos.Sessions.Delete(t.Context(), owner, gone.GetId())
		require.NoError(t, err)

		for id, want := range map[string]bool{
			"claude-claimed": true, "claude-started": true, "claude-given": true, "claude-now": true,
			"claude-deleted": true, "claude-mine": false, "claude-mine-deleted": false, "claude-never": false,
		} {
			got, err := repos.Sessions.ConversationHeldByOthers(t.Context(), owner, id)
			require.NoError(t, err)
			assert.Equal(t, want, got, id)
		}
		// The conversations of the owner are the others' for anyone else.
		for _, id := range []string{"claude-mine", "claude-mine-deleted", "claude-started"} {
			got, err := repos.Sessions.ConversationHeldByOthers(t.Context(), third.ID, id)
			require.NoError(t, err)
			assert.True(t, got, id)
		}
		theirs, err := repos.Sessions.ConversationHeldByOthers(t.Context(), other.ID, "claude-started")
		require.NoError(t, err)
		assert.False(t, theirs, "the user's own conversations are not the others'")
	})

	t.Run("forgets the executor session", func(t *testing.T) {
		repos, owner := setUp(t, open)
		s := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, s.GetId(), "claude-1"))

		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, s.GetId(), ""))
		recorded, started, err := repos.Sessions.ExecutorSessionID(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		_, err = repos.Sessions.GetByExecutorSessionID(t.Context(), owner, "claude-1")

		assert.Empty(t, recorded)
		assert.False(t, started)
		require.ErrorIs(t, err, session.ErrNotFound)
	})

	t.Run("claims an executor session the agent has not started yet", func(t *testing.T) {
		repos, owner := setUp(t, open)
		first, second := Full(), Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, first))
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, second))

		require.NoError(t, repos.Sessions.ClaimExecutorSessionID(t.Context(), owner, first.GetId(), "claude-1"))
		claimed, started, err := repos.Sessions.ExecutorSessionID(t.Context(), owner, first.GetId())
		require.NoError(t, err)
		found, err := repos.Sessions.GetByExecutorSessionID(t.Context(), owner, "claude-1")
		require.NoError(t, err)
		taken := repos.Sessions.ClaimExecutorSessionID(t.Context(), owner, second.GetId(), "claude-1")
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, first.GetId(), "claude-1"))
		_, startedNow, err := repos.Sessions.ExecutorSessionID(t.Context(), owner, first.GetId())
		require.NoError(t, err)

		assert.Equal(t, "claude-1", claimed)
		assert.False(t, started)
		assert.Equal(t, first.GetId(), found.GetId())
		require.ErrorIs(t, taken, session.ErrExists)
		assert.True(t, startedNow)
		require.ErrorIs(t, repos.Sessions.ClaimExecutorSessionID(t.Context(), owner, mustID(t), "claude-2"), session.ErrNotFound)
	})

	t.Run("refuses an executor session two sessions share", func(t *testing.T) {
		repos, owner := setUp(t, open)
		first, second := Full(), Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, first))
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, second))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, first.GetId(), "claude-1"))

		err := repos.Sessions.SetExecutorSessionID(t.Context(), owner, second.GetId(), "claude-1")

		require.ErrorIs(t, err, session.ErrExists)
	})

	t.Run("does not record the executor session of an unknown session", func(t *testing.T) {
		repos, owner := setUp(t, open)

		err := repos.Sessions.SetExecutorSessionID(t.Context(), owner, mustID(t), "claude-1")
		require.ErrorIs(t, err, session.ErrNotFound)
		_, _, err = repos.Sessions.ExecutorSessionID(t.Context(), owner, mustID(t))
		require.ErrorIs(t, err, session.ErrNotFound)
	})

	t.Run("never shows a user the sessions of another", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		s := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), owner, s))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), owner, s.GetId(), "claude-1"))

		_, err = repos.Sessions.Get(t.Context(), other.ID, s.GetId())
		require.ErrorIs(t, err, session.ErrNotFound)
		listed, err := repos.Sessions.List(t.Context(), other.ID, true)
		require.NoError(t, err)
		assert.Empty(t, listed)
		paged, _, err := repos.Sessions.ListPage(t.Context(), other.ID, session.Page{IncludeArchived: true})
		require.NoError(t, err)
		assert.Empty(t, paged)
		require.ErrorIs(t, repos.Sessions.Update(t.Context(), other.ID, proto.CloneOf(s)), session.ErrNotFound)
		require.ErrorIs(t, repos.Sessions.SetExecutorSessionID(t.Context(), other.ID, s.GetId(), "x"), session.ErrNotFound)
		_, _, err = repos.Sessions.ExecutorSessionID(t.Context(), other.ID, s.GetId())
		require.ErrorIs(t, err, session.ErrNotFound)
		_, err = repos.Sessions.GetByExecutorSessionID(t.Context(), other.ID, "claude-1")
		require.ErrorIs(t, err, session.ErrNotFound)
		child := Full()
		child.ParentSessionId = s.GetId()
		require.ErrorIs(t, repos.Sessions.Create(t.Context(), other.ID, child), session.ErrNotFound)

		// The executor of another user may use the same identifier.
		theirs := Full()
		require.NoError(t, repos.Sessions.Create(t.Context(), other.ID, theirs))
		require.NoError(t, repos.Sessions.SetExecutorSessionID(t.Context(), other.ID, theirs.GetId(), "claude-1"))
		got, err := repos.Sessions.Get(t.Context(), owner, s.GetId())
		require.NoError(t, err)
		Equal(t, s, got)
	})
}

// Full returns a new session with every field filled but its identifier and times.
func Full() *hubloov1.Session {
	return &hubloov1.Session{
		MachineId: "mch_01jzzzzzzzzzzzzzzzzzzzzzzz",
		Kind:      "claude_code",
		Title:     "Fix the login",
		State:     hubloov1.SessionState_SESSION_STATE_WAITING,
		Cwd:       "/Users/me/code/app",
		Settings: &hubloov1.SessionSettings{
			Model: "claude-opus-5-5", Effort: "high", PermissionMode: "plan",
			Env: map[string]string{"ANTHROPIC_BASE_URL": "https://example.com"}, ArchiveOnMerge: true,
		},
		Summary:       "Fixed the login",
		EffortPending: true,
		Failure:       &hubloov1.SessionFailure{Kind: hubloov1.NoticeKind_NOTICE_KIND_FAILED, Code: "EXECUTOR_FAILED"},
		PendingPermissions: []*hubloov1.PermissionRequest{
			{RequestId: "req_1", ToolName: "Bash", InputJson: `{"command":"ls"}`},
			{RequestId: "req_2", ToolName: "Edit", InputJson: `{"file_path":"main.go"}`},
		},
	}
}

// Equal fails the test when two sessions differ.
func Equal(t *testing.T, want, got *hubloov1.Session) {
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

func mustID(t *testing.T) string {
	t.Helper()
	sessionID, err := id.New("ses")
	require.NoError(t, err)
	return sessionID
}

func ids(sessions []*hubloov1.Session) []string {
	out := make([]string, 0, len(sessions))
	for _, s := range sessions {
		out = append(out, s.GetId())
	}
	return out
}
