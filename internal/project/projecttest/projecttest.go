// Package projecttest is the contract every ProjectRepository passes.
package projecttest

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Repositories are the repositories the contract runs against, sharing one store.
type Repositories struct {
	Users    user.UserRepository
	Projects project.ProjectRepository
}

// Remote returns a project known by its remote.
func Remote() *hubloov1.Project {
	return &hubloov1.Project{Name: "api", Remote: "github.com/hubloo/api", Folder: "/work/api"}
}

// Local returns a project without a remote, known by its folder.
func Local() *hubloov1.Project {
	return &hubloov1.Project{Name: "notes", Folder: "/work/notes"}
}

// Run runs the contract against the repositories open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("creates a project and gets it back", func(t *testing.T) {
		repos, owner := setUp(t, open)
		p := Remote()

		created, err := repos.Projects.Ensure(t.Context(), owner, p)
		require.NoError(t, err)
		got, err := repos.Projects.Get(t.Context(), owner, p.GetId())

		require.NoError(t, err)
		assert.True(t, created)
		assert.True(t, id.HasPrefix(p.GetId(), "prj"))
		assert.WithinDuration(t, time.Now(), p.GetCreateTime().AsTime(), time.Minute)
		assert.Equal(t, p.GetCreateTime().AsTime(), p.GetUpdateTime().AsTime())
		Equal(t, p, got)
	})

	t.Run("finds the project of a remote again", func(t *testing.T) {
		repos, owner := setUp(t, open)
		first := Remote()
		_, err := repos.Projects.Ensure(t.Context(), owner, first)
		require.NoError(t, err)

		again := Remote()
		created, err := repos.Projects.Ensure(t.Context(), owner, again)

		require.NoError(t, err)
		assert.False(t, created)
		Equal(t, first, again)
	})

	t.Run("keeps the folder the project of a remote was created with", func(t *testing.T) {
		repos, owner := setUp(t, open)
		first := Remote()
		_, err := repos.Projects.Ensure(t.Context(), owner, first)
		require.NoError(t, err)

		clone := Remote()
		clone.Folder = "/elsewhere/api"
		clone.UpdateTime = timestamppb.New(first.GetUpdateTime().AsTime().Add(time.Hour))
		created, err := repos.Projects.Ensure(t.Context(), owner, clone)
		require.NoError(t, err)
		got, err := repos.Projects.Get(t.Context(), owner, first.GetId())

		require.NoError(t, err)
		assert.False(t, created)
		Equal(t, first, clone)
		Equal(t, first, got)
	})

	t.Run("gives a remote's project named in lower case the case of its name", func(t *testing.T) {
		repos, owner := setUp(t, open)
		first := Remote()
		_, err := repos.Projects.Ensure(t.Context(), owner, first)
		require.NoError(t, err)

		recased := Remote()
		recased.Name = "API"
		changed, err := repos.Projects.Ensure(t.Context(), owner, recased)
		require.NoError(t, err)
		lower := Remote()
		changedBack, err := repos.Projects.Ensure(t.Context(), owner, lower)
		require.NoError(t, err)
		other := Remote()
		other.Name = "service"
		changedOther, err := repos.Projects.Ensure(t.Context(), owner, other)
		require.NoError(t, err)
		got, err := repos.Projects.Get(t.Context(), owner, first.GetId())

		require.NoError(t, err)
		assert.True(t, changed, "a renamed project changed")
		assert.Equal(t, first.GetId(), recased.GetId())
		assert.Equal(t, "API", recased.GetName())
		assert.False(t, changedBack, "a name never goes back to lower case")
		assert.Equal(t, "API", lower.GetName())
		assert.False(t, changedOther, "another name is no change of case")
		assert.Equal(t, "API", got.GetName())
		assert.Equal(t, first.GetUpdateTime().AsTime(), got.GetUpdateTime().AsTime(), "a rename is no activity")
	})

	t.Run("keeps the name of a local project whatever its case", func(t *testing.T) {
		repos, owner := setUp(t, open)
		_, err := repos.Projects.Ensure(t.Context(), owner, Local())
		require.NoError(t, err)

		again := Local()
		again.Name = "Notes"
		changed, err := repos.Projects.Ensure(t.Context(), owner, again)

		require.NoError(t, err)
		assert.False(t, changed)
		assert.Equal(t, "notes", again.GetName())
	})

	t.Run("knows a local project by its folder", func(t *testing.T) {
		repos, owner := setUp(t, open)
		notes := Local()
		_, err := repos.Projects.Ensure(t.Context(), owner, notes)
		require.NoError(t, err)

		again := Local()
		created, err := repos.Projects.Ensure(t.Context(), owner, again)
		require.NoError(t, err)
		other := Local()
		other.Folder = "/work/other"
		_, err = repos.Projects.Ensure(t.Context(), owner, other)
		require.NoError(t, err)

		assert.False(t, created)
		assert.Equal(t, notes.GetId(), again.GetId())
		assert.NotEqual(t, notes.GetId(), other.GetId())
	})

	t.Run("tells a remote project from a local one in the same folder", func(t *testing.T) {
		repos, owner := setUp(t, open)
		local := Local()
		local.Folder = Remote().GetFolder()
		_, err := repos.Projects.Ensure(t.Context(), owner, local)
		require.NoError(t, err)

		remote := Remote()
		_, err = repos.Projects.Ensure(t.Context(), owner, remote)

		require.NoError(t, err)
		assert.NotEqual(t, local.GetId(), remote.GetId())
	})

	t.Run("lists the projects of the user by their update time, the most recent first", func(t *testing.T) {
		repos, owner := setUp(t, open)
		older, newer, moved := Remote(), Local(), Local()
		older.UpdateTime = timestamppb.New(time.Now().Add(-2 * time.Hour))
		newer.UpdateTime = timestamppb.New(time.Now().Add(-time.Hour))
		moved.Folder = "/work/moved"
		moved.CreateTime = timestamppb.New(time.Now().Add(-3 * time.Hour))
		for _, p := range []*hubloov1.Project{older, newer, moved} {
			_, err := repos.Projects.Ensure(t.Context(), owner, p)
			require.NoError(t, err)
		}

		listed, err := repos.Projects.List(t.Context(), owner)

		require.NoError(t, err)
		require.Len(t, listed, 3)
		Equal(t, newer, listed[0])
		Equal(t, older, listed[1])
		Equal(t, moved, listed[2])
		assert.Equal(t, moved.GetCreateTime().AsTime(), moved.GetUpdateTime().AsTime())
	})

	t.Run("refuses a project that already has an identifier", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		theirs := Remote()
		_, err = repos.Projects.Ensure(t.Context(), other.ID, theirs)
		require.NoError(t, err)

		// Whether the identifier is taken by another user or free, the answer is the same.
		taken := Remote()
		taken.Id = theirs.GetId()
		free := Remote()
		free.Id = mustID(t)

		_, err = repos.Projects.Ensure(t.Context(), owner, taken)
		require.ErrorIs(t, err, project.ErrIDGiven)
		_, err = repos.Projects.Ensure(t.Context(), owner, free)
		require.ErrorIs(t, err, project.ErrIDGiven)
		listed, err := repos.Projects.List(t.Context(), owner)
		require.NoError(t, err)
		assert.Empty(t, listed)
	})

	t.Run("refuses a project without remote and folder", func(t *testing.T) {
		repos, owner := setUp(t, open)

		_, err := repos.Projects.Ensure(t.Context(), owner, &hubloov1.Project{Name: "nothing"})

		require.ErrorIs(t, err, project.ErrNoIdentity)
	})

	t.Run("refuses a project of an unknown user", func(t *testing.T) {
		repos, _ := setUp(t, open)
		p := Remote()

		_, err := repos.Projects.Ensure(t.Context(), "usr_unknown", p)

		require.ErrorIs(t, err, user.ErrNotFound)
		assert.Empty(t, p.GetId())
	})

	t.Run("does not find a project that does not exist", func(t *testing.T) {
		repos, owner := setUp(t, open)

		_, err := repos.Projects.Get(t.Context(), owner, mustID(t))

		require.ErrorIs(t, err, project.ErrNotFound)
	})

	t.Run("keeps the projects of each user apart", func(t *testing.T) {
		repos, owner := setUp(t, open)
		other, err := repos.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		mine, theirs := Remote(), Remote()
		_, err = repos.Projects.Ensure(t.Context(), owner, mine)
		require.NoError(t, err)
		created, err := repos.Projects.Ensure(t.Context(), other.ID, theirs)
		require.NoError(t, err)

		assert.True(t, created)
		assert.NotEqual(t, mine.GetId(), theirs.GetId())
		_, err = repos.Projects.Get(t.Context(), owner, theirs.GetId())
		require.ErrorIs(t, err, project.ErrNotFound)
		listed, err := repos.Projects.List(t.Context(), owner)
		require.NoError(t, err)
		require.Len(t, listed, 1)
		Equal(t, mine, listed[0])
	})
}

// Equal asserts that two projects hold the same fields, comparing their times to the nanosecond.
func Equal(t *testing.T, want, got *hubloov1.Project) {
	t.Helper()
	assert.True(t, proto.Equal(want, got), "want %v, got %v", want, got)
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
	projectID, err := id.New("prj")
	require.NoError(t, err)
	return projectID
}
