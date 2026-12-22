// Package tasktest is the contract every Repository and every Files of the tasks pass.
package tasktest

import (
	"context"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/iotest"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Repositories are the repositories the contract runs against, sharing one store.
type Repositories struct {
	Users user.UserRepository
	Tasks task.Repository
}

// fixture is an owner with a space, and a stranger.
type fixture struct {
	repo            task.Repository
	owner, stranger string
	space           string
}

func setUp(t *testing.T, open func(t *testing.T) Repositories) fixture {
	t.Helper()
	repos := open(t)
	owner, err := repos.Users.EnsureDefault(t.Context())
	require.NoError(t, err)
	stranger, err := repos.Users.Create(t.Context(), "stranger")
	require.NoError(t, err)
	space, err := repos.Tasks.CreateSpace(t.Context(), owner.ID, "Home")
	require.NoError(t, err)
	return fixture{repo: repos.Tasks, owner: owner.ID, stranger: stranger.ID, space: space.GetId()}
}

// create creates a task under parent, at the top when it is empty.
func (f fixture) create(t *testing.T, parent, title string) *hubloov1.Task {
	t.Helper()
	made, err := f.repo.Create(t.Context(), f.owner, task.NewTask{SpaceID: f.space, ParentID: parent, Title: title})
	require.NoError(t, err)
	return made
}

func (f fixture) titles(t *testing.T) []string {
	t.Helper()
	listed, err := f.repo.List(t.Context(), f.owner, f.space)
	require.NoError(t, err)
	titles := make([]string, len(listed))
	for i, it := range listed {
		titles[i] = it.GetTitle()
	}
	return titles
}

func (f fixture) names(t *testing.T) []string {
	t.Helper()
	spaces, err := f.repo.Spaces(t.Context(), f.owner)
	require.NoError(t, err)
	names := make([]string, len(spaces))
	for i, s := range spaces {
		names[i] = s.GetName()
	}
	return names
}

func equal(t *testing.T, want, got proto.Message) {
	t.Helper()
	assert.True(t, proto.Equal(want, got), "want %v, got %v", want, got)
}

// Run runs the contract of the Repository against those open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()
	t.Run("spaces", func(t *testing.T) { runSpaces(t, open) })
	t.Run("tasks", func(t *testing.T) { runTasks(t, open) })
	t.Run("what a task holds", func(t *testing.T) { runHeld(t, open) })
	t.Run("another user", func(t *testing.T) { runStranger(t, open) })
}

func runSpaces(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("creates a space, the last of the user", func(t *testing.T) {
		f := setUp(t, open)

		made, err := f.repo.CreateSpace(t.Context(), f.owner, "Work")

		require.NoError(t, err)
		assert.True(t, id.HasPrefix(made.GetId(), "spc"))
		assert.WithinDuration(t, time.Now(), made.GetCreateTime().AsTime(), time.Minute)
		got, err := f.repo.Space(t.Context(), f.owner, made.GetId())
		require.NoError(t, err)
		equal(t, made, got)
		assert.Equal(t, []string{"Home", "Work"}, f.names(t))
	})

	t.Run("refuses a space of an unknown user", func(t *testing.T) {
		f := setUp(t, open)

		_, err := f.repo.CreateSpace(t.Context(), "usr_unknown", "Work")

		require.ErrorIs(t, err, user.ErrNotFound)
	})

	t.Run("counts the tasks at the top and shows what asks the most", func(t *testing.T) {
		f := setUp(t, open)
		first, second := f.create(t, "", "First"), f.create(t, "", "Second")
		sub := f.create(t, first.GetId(), "Sub")
		first.Status = hubloov1.TaskStatus_TASK_STATUS_DONE
		_, err := f.repo.Update(t.Context(), f.owner, first)
		require.NoError(t, err)
		sub.Status = hubloov1.TaskStatus_TASK_STATUS_BLOCKED
		sub, err = f.repo.Update(t.Context(), f.owner, sub)
		require.NoError(t, err)

		got, err := f.repo.Space(t.Context(), f.owner, second.GetSpaceId())

		require.NoError(t, err)
		assert.EqualValues(t, 2, got.GetTaskCount())
		assert.EqualValues(t, 1, got.GetDoneCount())
		assert.Equal(t, hubloov1.TaskStatus_TASK_STATUS_TODO, got.GetStatus())
		assert.Equal(t, sub.GetUpdateTime().AsTime(), got.GetUpdateTime().AsTime())
	})

	t.Run("renames a space", func(t *testing.T) {
		f := setUp(t, open)

		require.NoError(t, f.repo.RenameSpace(t.Context(), f.owner, f.space, "House"))

		assert.Equal(t, []string{"House"}, f.names(t))
		require.ErrorIs(t, f.repo.RenameSpace(t.Context(), f.owner, "spc_gone", "House"), task.ErrSpaceNotFound)
	})

	t.Run("places a space before another, or last", func(t *testing.T) {
		f := setUp(t, open)
		work, err := f.repo.CreateSpace(t.Context(), f.owner, "Work")
		require.NoError(t, err)
		_, err = f.repo.CreateSpace(t.Context(), f.owner, "Club")
		require.NoError(t, err)

		require.NoError(t, f.repo.PlaceSpace(t.Context(), f.owner, work.GetId(), f.space))
		assert.Equal(t, []string{"Work", "Home", "Club"}, f.names(t))
		require.NoError(t, f.repo.PlaceSpace(t.Context(), f.owner, work.GetId(), ""))
		assert.Equal(t, []string{"Home", "Club", "Work"}, f.names(t))
		require.ErrorIs(t, f.repo.PlaceSpace(t.Context(), f.owner, "spc_gone", ""), task.ErrSpaceNotFound)
		require.ErrorIs(t, f.repo.PlaceSpace(t.Context(), f.owner, work.GetId(), "spc_gone"), task.ErrSpaceNotFound)
	})

	t.Run("deletes a space with its tasks", func(t *testing.T) {
		f := setUp(t, open)
		sub := f.create(t, f.create(t, "", "Task").GetId(), "Sub")

		require.NoError(t, f.repo.DeleteSpace(t.Context(), f.owner, f.space))

		_, err := f.repo.Space(t.Context(), f.owner, f.space)
		require.ErrorIs(t, err, task.ErrSpaceNotFound)
		_, err = f.repo.Get(t.Context(), f.owner, sub.GetId())
		require.ErrorIs(t, err, task.ErrNotFound)
		require.ErrorIs(t, f.repo.DeleteSpace(t.Context(), f.owner, f.space), task.ErrSpaceNotFound)
	})
}

func runTasks(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("creates a task to do", func(t *testing.T) {
		f := setUp(t, open)

		made := f.create(t, "", "Share a ride")

		assert.True(t, id.HasPrefix(made.GetId(), "tsk"))
		assert.Equal(t, hubloov1.TaskStatus_TASK_STATUS_TODO, made.GetStatus())
		assert.Equal(t, f.space, made.GetSpaceId())
		assert.WithinDuration(t, time.Now(), made.GetCreateTime().AsTime(), time.Minute)
		got, err := f.repo.Get(t.Context(), f.owner, made.GetId())
		require.NoError(t, err)
		equal(t, made, got)
	})

	t.Run("puts a new task first and a new sub-task last", func(t *testing.T) {
		f := setUp(t, open)
		top := f.create(t, "", "One")
		f.create(t, "", "Two")
		f.create(t, top.GetId(), "One a")
		f.create(t, top.GetId(), "One b")

		listed, err := f.repo.List(t.Context(), f.owner, f.space)

		require.NoError(t, err)
		tree := task.NewTree(listed)
		assert.Equal(t, "Two", tree.Subtasks("")[0].GetTitle())
		assert.Equal(t, "One", tree.Subtasks("")[1].GetTitle())
		assert.Equal(t, "One a", tree.Subtasks(top.GetId())[0].GetTitle())
		assert.Equal(t, "One b", tree.Subtasks(top.GetId())[1].GetTitle())
	})

	t.Run("refuses a task in a space or under a task that is not there", func(t *testing.T) {
		f := setUp(t, open)
		other, err := f.repo.CreateSpace(t.Context(), f.owner, "Work")
		require.NoError(t, err)
		top := f.create(t, "", "One")

		_, err = f.repo.Create(t.Context(), f.owner, task.NewTask{SpaceID: "spc_gone", Title: "Lost"})
		require.ErrorIs(t, err, task.ErrSpaceNotFound)
		_, err = f.repo.Create(t.Context(), f.owner, task.NewTask{SpaceID: f.space, ParentID: "tsk_gone", Title: "Lost"})
		require.ErrorIs(t, err, task.ErrNotFound)
		_, err = f.repo.Create(t.Context(), f.owner, task.NewTask{SpaceID: other.GetId(), ParentID: top.GetId(), Title: "Lost"})
		require.ErrorIs(t, err, task.ErrNotFound)
	})

	t.Run("writes the fields of a task", func(t *testing.T) {
		f := setUp(t, open)
		one, two := f.create(t, "", "One"), f.create(t, "", "Two")
		one.Title, one.Description, one.Status = "Uno", "The first", hubloov1.TaskStatus_TASK_STATUS_RUNNING
		one.Folders = []*hubloov1.TaskFolder{
			{Name: "api", Path: "/work/api", Remote: "github.com/hubloo/api"}, {Name: "mac", Path: "/work/app/mac", Place: "mac"},
		}
		one.WaitsForIds = []string{two.GetId()}

		written, err := f.repo.Update(t.Context(), f.owner, one)

		require.NoError(t, err)
		assert.False(t, written.GetUpdateTime().AsTime().Before(one.GetUpdateTime().AsTime()))
		one.UpdateTime = written.GetUpdateTime()
		equal(t, one, written)
		one.Folders, one.WaitsForIds = nil, nil
		written, err = f.repo.Update(t.Context(), f.owner, one)
		require.NoError(t, err)
		assert.Empty(t, written.GetFolders())
		assert.Empty(t, written.GetWaitsForIds())
	})

	t.Run("keeps what blocks a task until it is blocked no longer", func(t *testing.T) {
		f := setUp(t, open)
		one := f.create(t, "", "One")
		one.Status, one.BlockedReason = hubloov1.TaskStatus_TASK_STATUS_BLOCKED, "The schematic is missing."

		written, err := f.repo.Update(t.Context(), f.owner, one)
		require.NoError(t, err)
		assert.Equal(t, "The schematic is missing.", written.GetBlockedReason())

		written.Status = hubloov1.TaskStatus_TASK_STATUS_RUNNING
		written, err = f.repo.Update(t.Context(), f.owner, written)
		require.NoError(t, err)
		assert.Empty(t, written.GetBlockedReason())
	})

	t.Run("refuses to write a task that is not there, or that waits for one that is not", func(t *testing.T) {
		f := setUp(t, open)
		one := f.create(t, "", "One")

		_, err := f.repo.Update(t.Context(), f.owner, &hubloov1.Task{Id: "tsk_gone", Title: "Lost"})
		require.ErrorIs(t, err, task.ErrNotFound)
		one.Title, one.WaitsForIds = "Changed", []string{"tsk_gone"}
		_, err = f.repo.Update(t.Context(), f.owner, one)
		require.ErrorIs(t, err, task.ErrNotFound)
		assert.Equal(t, []string{"One"}, f.titles(t))
	})

	t.Run("places a task among those of its parent", func(t *testing.T) {
		f := setUp(t, open)
		top := f.create(t, "", "Top")
		a, b, c := f.create(t, top.GetId(), "a"), f.create(t, top.GetId(), "b"), f.create(t, top.GetId(), "c")
		order := func() []string {
			listed, err := f.repo.List(t.Context(), f.owner, f.space)
			require.NoError(t, err)
			var titles []string
			for _, it := range task.NewTree(listed).Subtasks(top.GetId()) {
				titles = append(titles, it.GetTitle())
			}
			return titles
		}

		require.NoError(t, f.repo.Place(t.Context(), f.owner, c.GetId(), a.GetId()))
		assert.Equal(t, []string{"c", "a", "b"}, order())
		require.NoError(t, f.repo.Place(t.Context(), f.owner, a.GetId(), ""))
		assert.Equal(t, []string{"c", "b", "a"}, order())
		require.ErrorIs(t, f.repo.Place(t.Context(), f.owner, a.GetId(), top.GetId()), task.ErrNotFound)
		require.ErrorIs(t, f.repo.Place(t.Context(), f.owner, "tsk_gone", ""), task.ErrNotFound)
		assert.Equal(t, "b", b.GetTitle())
	})

	t.Run("deletes a task with its sub-tasks, and frees those that waited for it", func(t *testing.T) {
		f := setUp(t, open)
		top := f.create(t, "", "Top")
		sub := f.create(t, top.GetId(), "Sub")
		other := f.create(t, "", "Other")
		other.WaitsForIds = []string{top.GetId()}
		_, err := f.repo.Update(t.Context(), f.owner, other)
		require.NoError(t, err)

		require.NoError(t, f.repo.Delete(t.Context(), f.owner, top.GetId()))

		_, err = f.repo.Get(t.Context(), f.owner, sub.GetId())
		require.ErrorIs(t, err, task.ErrNotFound)
		got, err := f.repo.Get(t.Context(), f.owner, other.GetId())
		require.NoError(t, err)
		assert.Empty(t, got.GetWaitsForIds())
		require.ErrorIs(t, f.repo.Delete(t.Context(), f.owner, top.GetId()), task.ErrNotFound)
	})
}

func runHeld(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()

	t.Run("keeps the criteria in their order", func(t *testing.T) {
		f := setUp(t, open)
		it := f.create(t, "", "Task")
		first, err := f.repo.AddCriterion(t.Context(), f.owner, it.GetId(), "The link opens")
		require.NoError(t, err)
		second, err := f.repo.AddCriterion(t.Context(), f.owner, it.GetId(), "The tests pass")
		require.NoError(t, err)
		assert.True(t, id.HasPrefix(first.GetId(), "crt"))

		first.Text, first.Done = "The link opens without an account", true
		require.NoError(t, f.repo.UpdateCriterion(t.Context(), f.owner, it.GetId(), first))
		got, err := f.repo.Get(t.Context(), f.owner, it.GetId())
		require.NoError(t, err)
		require.Len(t, got.GetCriteria(), 2)
		equal(t, first, got.GetCriteria()[0])
		equal(t, second, got.GetCriteria()[1])

		require.NoError(t, f.repo.DeleteCriterion(t.Context(), f.owner, it.GetId(), first.GetId()))
		got, err = f.repo.Get(t.Context(), f.owner, it.GetId())
		require.NoError(t, err)
		assert.Len(t, got.GetCriteria(), 1)
	})

	t.Run("knows the criteria of a task by that task alone", func(t *testing.T) {
		f := setUp(t, open)
		it, other := f.create(t, "", "Task"), f.create(t, "", "Other")
		c, err := f.repo.AddCriterion(t.Context(), f.owner, it.GetId(), "The link opens")
		require.NoError(t, err)

		require.ErrorIs(t, f.repo.UpdateCriterion(t.Context(), f.owner, other.GetId(), c), task.ErrCriterionNotFound)
		require.ErrorIs(t, f.repo.DeleteCriterion(t.Context(), f.owner, other.GetId(), c.GetId()), task.ErrCriterionNotFound)
		require.ErrorIs(t, f.repo.DeleteCriterion(t.Context(), f.owner, "tsk_gone", c.GetId()), task.ErrCriterionNotFound)
		_, err = f.repo.AddCriterion(t.Context(), f.owner, "tsk_gone", "Lost")
		require.ErrorIs(t, err, task.ErrNotFound)
	})

	t.Run("keeps the intention, its document apart", func(t *testing.T) {
		f := setUp(t, open)
		it, other := f.create(t, "", "Task"), f.create(t, "", "Other")
		document, err := f.repo.Document(t.Context(), f.owner, it.GetId())
		require.NoError(t, err)
		assert.Empty(t, document)
		assert.False(t, it.GetHasIntention())

		for _, in := range []task.Intention{
			{Document: "# Why", Wants: []string{"Share", "Stop"}, NotWants: []string{"An account"}},
			{Document: "# Why, again", Wants: []string{"Share"}},
		} {
			require.NoError(t, f.repo.WriteIntention(t.Context(), f.owner, it.GetId(), in))

			got, err := f.repo.Get(t.Context(), f.owner, it.GetId())
			require.NoError(t, err)
			assert.True(t, got.GetHasIntention())
			assert.Equal(t, in.Wants, got.GetWants())
			assert.Equal(t, in.NotWants, got.GetNotWants())
			document, err = f.repo.Document(t.Context(), f.owner, it.GetId())
			require.NoError(t, err)
			assert.Equal(t, in.Document, document)
		}
		listed, err := f.repo.Get(t.Context(), f.owner, other.GetId())
		require.NoError(t, err)
		equal(t, other, listed)
	})

	t.Run("counts the changes of what a task says, and nothing else", func(t *testing.T) {
		f := setUp(t, open)
		it := f.create(t, "", "Task")
		revision := func() int64 {
			got, err := f.repo.Revision(t.Context(), f.owner, it.GetId())
			require.NoError(t, err)
			return got
		}
		update := func(change func(it *hubloov1.Task)) func() error {
			return func() error {
				change(it)
				_, err := f.repo.Update(t.Context(), f.owner, it)
				return err
			}
		}
		criterion, err := f.repo.AddCriterion(t.Context(), f.owner, it.GetId(), "The link opens")
		require.NoError(t, err)
		criterionWith := func(change func()) func() error {
			return func() error {
				change()
				return f.repo.UpdateCriterion(t.Context(), f.owner, it.GetId(), criterion)
			}
		}
		for _, step := range []struct {
			name string
			says bool
			do   func() error
		}{
			{"the title", true, update(func(it *hubloov1.Task) { it.Title = "Renamed" })},
			{"the description", true, update(func(it *hubloov1.Task) { it.Description = "Live" })},
			{"the status", false, update(func(it *hubloov1.Task) { it.Status = hubloov1.TaskStatus_TASK_STATUS_RUNNING })},
			{"a folder", false, update(func(it *hubloov1.Task) { it.Folders = []*hubloov1.TaskFolder{{Name: "api", Path: "/api"}} })},
			{"the intention", true, func() error {
				return f.repo.WriteIntention(t.Context(), f.owner, it.GetId(), task.Intention{Document: "# Why"})
			}},
			{"the text of a criterion", true, criterionWith(func() { criterion.Text = "It opens" })},
			{"a criterion met", false, criterionWith(func() { criterion.Done = true })},
			{"a new criterion", true, func() error {
				_, err := f.repo.AddCriterion(t.Context(), f.owner, it.GetId(), "The tests pass")
				return err
			}},
			{"a criterion deleted", true, func() error {
				return f.repo.DeleteCriterion(t.Context(), f.owner, it.GetId(), criterion.GetId())
			}},
			{"a comment", false, func() error {
				_, err := f.repo.AddComment(t.Context(), f.owner, it.GetId(), "Hello")
				return err
			}},
			{"an artefact", false, func() error {
				_, err := f.repo.AddArtefact(t.Context(), f.owner, task.NewArtefact{TaskID: it.GetId(), Name: "map", URL: "https://hubloo.com"})
				return err
			}},
			{"a pull request", false, func() error {
				return f.repo.PutPullRequest(t.Context(), f.owner, it.GetId(), &hubloov1.TaskPullRequest{Repository: "hubloo/api", Number: 1})
			}},
		} {
			before := revision()
			require.NoError(t, step.do(), step.name)
			assert.Equal(t, step.says, revision() > before, step.name)
		}
	})

	t.Run("keeps the artefact that proves a criterion", func(t *testing.T) {
		f := setUp(t, open)
		it := f.create(t, "", "Task")
		c, err := f.repo.AddCriterion(t.Context(), f.owner, it.GetId(), "The link opens")
		require.NoError(t, err)
		proof, err := f.repo.AddArtefact(t.Context(), f.owner, task.NewArtefact{TaskID: it.GetId(), Name: "map", URL: "https://hubloo.com"})
		require.NoError(t, err)
		read := func() *hubloov1.TaskCriterion {
			got, err := f.repo.Get(t.Context(), f.owner, it.GetId())
			require.NoError(t, err)
			require.Len(t, got.GetCriteria(), 1)
			return got.GetCriteria()[0]
		}

		c.Done, c.ProofArtefactId = true, proof.GetId()
		require.NoError(t, f.repo.UpdateCriterion(t.Context(), f.owner, it.GetId(), c))
		equal(t, c, read())

		c.Done, c.ProofArtefactId = false, ""
		require.NoError(t, f.repo.UpdateCriterion(t.Context(), f.owner, it.GetId(), c))
		equal(t, c, read())
		c.ProofArtefactId = "art_gone"
		require.Error(t, f.repo.UpdateCriterion(t.Context(), f.owner, it.GetId(), c))
	})

	t.Run("keeps the pull requests in the order they were recorded", func(t *testing.T) {
		f := setUp(t, open)
		it := f.create(t, "", "Task")
		put := func(repository string, number int32, title string) *hubloov1.TaskPullRequest {
			pr := &hubloov1.TaskPullRequest{
				Repository: repository, Number: number, Title: title, Url: "https://github.com/" + repository + "/pull/" + title,
			}
			require.NoError(t, f.repo.PutPullRequest(t.Context(), f.owner, it.GetId(), pr))
			return pr
		}
		put("hubloo/mac", 9, "Draw the map")
		api := put("hubloo/api", 9, "Share a ride")
		mac := put("hubloo/mac", 9, "Draw the map of a ride")

		got, err := f.repo.Get(t.Context(), f.owner, it.GetId())

		require.NoError(t, err)
		require.Len(t, got.GetPullRequests(), 2)
		equal(t, mac, got.GetPullRequests()[0])
		equal(t, api, got.GetPullRequests()[1])
	})

	t.Run("keeps the comments, the oldest first", func(t *testing.T) {
		f := setUp(t, open)
		it := f.create(t, "", "Task")
		first, err := f.repo.AddComment(t.Context(), f.owner, it.GetId(), "The maps are ready")
		require.NoError(t, err)
		_, err = f.repo.AddComment(t.Context(), f.owner, it.GetId(), "Thanks")
		require.NoError(t, err)

		got, err := f.repo.Comments(t.Context(), f.owner, it.GetId())

		require.NoError(t, err)
		require.Len(t, got, 2)
		assert.True(t, id.HasPrefix(first.GetId(), "cmt"))
		equal(t, first, got[0])
		_, err = f.repo.AddComment(t.Context(), f.owner, "tsk_gone", "Lost")
		require.ErrorIs(t, err, task.ErrNotFound)
	})

	t.Run("makes the same name the next version of an artefact", func(t *testing.T) {
		f := setUp(t, open)
		it := f.create(t, "", "Task")
		add := func(a task.NewArtefact) *hubloov1.Artefact {
			a.TaskID = it.GetId()
			added, err := f.repo.AddArtefact(t.Context(), f.owner, a)
			require.NoError(t, err)
			return added
		}
		report := task.NewArtefact{Kind: hubloov1.ArtefactKind_ARTEFACT_KIND_FILE, Name: "report.md", File: "a/1.md", MediaType: "text/markdown", Size: 12}
		first := add(report)
		link := add(task.NewArtefact{Kind: hubloov1.ArtefactKind_ARTEFACT_KIND_LINK, Name: "report.md", URL: "https://figma.com/file"})
		report.File, report.Size = "a/2.md", 20
		second := add(report)

		held, err := f.repo.Artefacts(t.Context(), f.owner, it.GetId())

		require.NoError(t, err)
		assert.True(t, id.HasPrefix(first.GetId(), "art"))
		assert.EqualValues(t, 1, first.GetVersion())
		assert.Equal(t, first.GetId(), second.GetId())
		assert.EqualValues(t, 2, second.GetVersion())
		assert.Equal(t, "a/2.md", second.GetPath())
		assert.EqualValues(t, 20, second.GetSize())
		require.Len(t, held, 2)
		equal(t, second, held[0])
		equal(t, link, held[1])
		files, err := f.repo.AllFiles(t.Context())
		require.NoError(t, err)
		assert.ElementsMatch(t, []string{"a/1.md", "a/2.md"}, files)
		report.TaskID = "tsk_gone"
		_, err = f.repo.AddArtefact(t.Context(), f.owner, report)
		require.ErrorIs(t, err, task.ErrNotFound)
	})
}

func runStranger(t *testing.T, open func(t *testing.T) Repositories) {
	t.Helper()
	f := setUp(t, open)
	it := f.create(t, "", "Task")
	c, err := f.repo.AddCriterion(t.Context(), f.owner, it.GetId(), "Secret")
	require.NoError(t, err)
	_, err = f.repo.AddComment(t.Context(), f.owner, it.GetId(), "Secret")
	require.NoError(t, err)
	_, err = f.repo.AddArtefact(t.Context(), f.owner, task.NewArtefact{TaskID: it.GetId(), Name: "secret", URL: "https://hubloo.com"})
	require.NoError(t, err)

	spaces, err := f.repo.Spaces(t.Context(), f.stranger)
	require.NoError(t, err)
	assert.Empty(t, spaces)
	listed, err := f.repo.List(t.Context(), f.stranger, f.space)
	require.NoError(t, err)
	assert.Empty(t, listed)
	comments, err := f.repo.Comments(t.Context(), f.stranger, it.GetId())
	require.NoError(t, err)
	assert.Empty(t, comments)
	artefacts, err := f.repo.Artefacts(t.Context(), f.stranger, it.GetId())
	require.NoError(t, err)
	assert.Empty(t, artefacts)

	for name, call := range map[string]func(ctx context.Context) error{
		"space":        func(ctx context.Context) error { _, err := f.repo.Space(ctx, f.stranger, f.space); return err },
		"rename":       func(ctx context.Context) error { return f.repo.RenameSpace(ctx, f.stranger, f.space, "Mine") },
		"place space":  func(ctx context.Context) error { return f.repo.PlaceSpace(ctx, f.stranger, f.space, "") },
		"delete space": func(ctx context.Context) error { return f.repo.DeleteSpace(ctx, f.stranger, f.space) },
		"create": func(ctx context.Context) error {
			_, err := f.repo.Create(ctx, f.stranger, task.NewTask{SpaceID: f.space, Title: "Mine"})
			return err
		},
	} {
		require.ErrorIs(t, call(t.Context()), task.ErrSpaceNotFound, name)
	}
	for name, call := range map[string]func(ctx context.Context) error{
		"get":    func(ctx context.Context) error { _, err := f.repo.Get(ctx, f.stranger, it.GetId()); return err },
		"update": func(ctx context.Context) error { _, err := f.repo.Update(ctx, f.stranger, it); return err },
		"place":  func(ctx context.Context) error { return f.repo.Place(ctx, f.stranger, it.GetId(), "") },
		"delete": func(ctx context.Context) error { return f.repo.Delete(ctx, f.stranger, it.GetId()) },
		"criterion": func(ctx context.Context) error {
			_, err := f.repo.AddCriterion(ctx, f.stranger, it.GetId(), "Mine")
			return err
		},
		"comment": func(ctx context.Context) error {
			_, err := f.repo.AddComment(ctx, f.stranger, it.GetId(), "Mine")
			return err
		},
		"revision": func(ctx context.Context) error { _, err := f.repo.Revision(ctx, f.stranger, it.GetId()); return err },
		"document": func(ctx context.Context) error { _, err := f.repo.Document(ctx, f.stranger, it.GetId()); return err },
		"intention": func(ctx context.Context) error {
			return f.repo.WriteIntention(ctx, f.stranger, it.GetId(), task.Intention{Document: "Mine"})
		},
		"pull request": func(ctx context.Context) error {
			return f.repo.PutPullRequest(ctx, f.stranger, it.GetId(), &hubloov1.TaskPullRequest{Repository: "me/mine", Number: 1})
		},
		"artefact": func(ctx context.Context) error {
			_, err := f.repo.AddArtefact(ctx, f.stranger, task.NewArtefact{TaskID: it.GetId(), Name: "mine"})
			return err
		},
	} {
		require.ErrorIs(t, call(t.Context()), task.ErrNotFound, name)
	}
	require.ErrorIs(t, f.repo.UpdateCriterion(t.Context(), f.stranger, it.GetId(), c), task.ErrCriterionNotFound)
}

// RunFiles runs the contract of the Files against those open returns, new and empty.
func RunFiles(t *testing.T, open func(t *testing.T) task.Files) {
	t.Helper()
	write := func(t *testing.T, files task.Files, taskID, name, content string) task.File {
		t.Helper()
		written, err := files.Write(t.Context(), taskID, name, strings.NewReader(content))
		require.NoError(t, err)
		return written
	}

	t.Run("keeps the bytes under a name that says nothing", func(t *testing.T) {
		files := open(t)

		written := write(t, files, "tsk_1", "Salary Review.PDF", "content")

		assert.EqualValues(t, 7, written.Size)
		assert.NotContains(t, strings.ToLower(files.Path(written.Name)), "salary")
		assert.NotContains(t, written.Name, "tsk_1")
		assert.Equal(t, ".pdf", filepath.Ext(written.Name))
		assert.True(t, filepath.IsAbs(files.Path(written.Name)))
		got, err := os.ReadFile(files.Path(written.Name))
		require.NoError(t, err)
		assert.Equal(t, "content", string(got))
		info, err := os.Stat(files.Path(written.Name))
		require.NoError(t, err)
		assert.Equal(t, os.FileMode(0o600), info.Mode().Perm())
	})

	t.Run("drops an extension that is not one", func(t *testing.T) {
		assert.Empty(t, filepath.Ext(write(t, open(t), "tsk_1", "notes.a b", "x").Name))
	})

	t.Run("opens the files of the machine, and nothing else", func(t *testing.T) {
		files := open(t)
		dir := t.TempDir()
		path := filepath.Join(dir, "shot.png")
		require.NoError(t, os.WriteFile(path, []byte("png"), 0o600))

		in, err := files.Open(path)

		require.NoError(t, err)
		content, err := io.ReadAll(in)
		require.NoError(t, err)
		require.NoError(t, in.Close())
		assert.Equal(t, "png", string(content))
		for _, none := range []string{dir, path + ".gone", "shot.png", ""} {
			_, err := files.Open(none)
			require.ErrorIs(t, err, task.ErrNoFile, none)
		}
	})

	t.Run("leaves nothing of a write that fails", func(t *testing.T) {
		files := open(t)
		kept := write(t, files, "tsk_1", "kept.txt", "kept")

		_, err := files.Write(t.Context(), "tsk_1", "lost.txt", io.MultiReader(strings.NewReader("half"), iotest.ErrReader(io.ErrClosedPipe)))
		require.ErrorIs(t, err, io.ErrClosedPipe)
		done, cancel := context.WithCancel(t.Context())
		cancel()
		_, err = files.Write(done, "tsk_1", "lost.txt", strings.NewReader("lost"))
		require.ErrorIs(t, err, context.Canceled)

		removed, err := files.Sweep(t.Context(), []string{kept.Name})
		require.NoError(t, err)
		assert.Zero(t, removed)
	})

	t.Run("removes a file, or those of a task", func(t *testing.T) {
		files := open(t)
		one, two, other := write(t, files, "tsk_1", "1.txt", "1"), write(t, files, "tsk_1", "2.txt", "2"), write(t, files, "tsk_2", "3.txt", "3")

		require.NoError(t, files.Remove(one.Name))
		require.NoError(t, files.Remove(one.Name))
		assert.NoFileExists(t, files.Path(one.Name))
		assert.FileExists(t, files.Path(two.Name))
		require.NoError(t, files.RemoveTask("tsk_1"))
		require.NoError(t, files.RemoveTask("tsk_1"))
		assert.NoFileExists(t, files.Path(two.Name))
		assert.FileExists(t, files.Path(other.Name))
	})

	t.Run("sweeps what is not known", func(t *testing.T) {
		files := open(t)
		removed, err := files.Sweep(t.Context(), nil)
		require.NoError(t, err)
		assert.Zero(t, removed)
		kept, lost, alone := write(t, files, "tsk_1", "1.txt", "1"), write(t, files, "tsk_1", "2.txt", "2"), write(t, files, "tsk_2", "3.txt", "3")

		removed, err = files.Sweep(t.Context(), []string{kept.Name})

		require.NoError(t, err)
		assert.Equal(t, 2, removed)
		assert.FileExists(t, files.Path(kept.Name))
		assert.NoFileExists(t, files.Path(lost.Name))
		assert.NoFileExists(t, files.Path(alone.Name))
	})
}
