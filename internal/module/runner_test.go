package module_test

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/view"
)

// block is a block whose view the test sets between runs.
type block struct {
	id       string
	order    int32
	requires []module.Capability
	view     *hubloov1.View
	err      error
}

func (b *block) ID() string                    { return b.id }
func (b *block) Order() int32                  { return b.order }
func (b *block) Requires() []module.Capability { return b.requires }
func (b *block) Compute(context.Context, module.Input) (*hubloov1.View, error) {
	return b.view, b.err
}

// actor is a block offering one action.
type actor struct {
	block
	ran []string
}

func (a *actor) Action(_ context.Context, in module.Input, actionID string) error {
	if actionID != "refresh" {
		return module.ErrActionNotFound
	}
	a.ran = append(a.ran, in.SessionID+"/"+actionID)
	return nil
}

var now = time.Date(2026, 11, 30, 10, 0, 0, 0, time.UTC)

func newRunner(t *testing.T, blocks ...module.Block) module.Runner {
	t.Helper()
	registry, err := module.NewRegistry(module.RegistryParams{Blocks: blocks})
	require.NoError(t, err)
	return module.NewRunner(registry)
}

func input(capabilities ...module.Capability) module.Input {
	return module.Input{SessionID: "ses_1", Now: now, Capabilities: capabilities}
}

func ids(states []*hubloov1.ModuleState) []string {
	out := make([]string, 0, len(states))
	for _, s := range states {
		out = append(out, s.GetModuleId())
	}
	return out
}

func TestTheFirstRunSendsEveryBlock(t *testing.T) {
	git := &block{id: "git", order: 50, requires: []module.Capability{module.CapabilityGit}, view: view.Section("Git", "")}
	ci := &block{id: "ci", order: 60, requires: []module.Capability{module.CapabilityChecks}, view: view.Section("CI", "")}
	empty := &block{id: "tasks", order: 40}
	r := newRunner(t, ci, git, empty)

	states, err := r.Run(t.Context(), input(module.CapabilityGit))

	require.NoError(t, err)
	require.Equal(t, []string{"tasks", "git", "ci"}, ids(states))
	got := states[1]
	assert.Equal(t, "ses_1", got.GetSessionId())
	assert.Equal(t, int32(50), got.GetOrder())
	assert.Equal(t, now.UnixMicro(), got.GetVersion())
	assert.True(t, proto.Equal(git.view, got.GetView()))
	assert.Nil(t, states[0].GetView(), "an empty block is removed, the app may hold it from before")
	assert.Nil(t, states[2].GetView(), "an inactive block is removed, the app may hold it from before")

	again, err := r.Run(t.Context(), input(module.CapabilityGit))
	require.NoError(t, err)
	assert.Empty(t, again)
}

func TestStatesAnswersTheLastBlocksThatShowSomething(t *testing.T) {
	git := &block{id: "git", order: 50, view: view.Section("Git", "")}
	ci := &block{id: "ci", order: 50, view: view.Section("CI", "")}
	tasks := &block{id: "tasks", order: 40, view: view.Section("Tasks", "")}
	empty := &block{id: "limits", order: 10}
	r := newRunner(t, git, ci, tasks, empty)
	assert.Empty(t, r.States("ses_1"))
	_, err := r.Run(t.Context(), input())
	require.NoError(t, err)
	tasks.view = nil
	_, err = r.Run(t.Context(), input())
	require.NoError(t, err)

	states := r.States("ses_1")

	assert.Equal(t, []string{"ci", "git"}, ids(states))
	assert.Equal(t, "ses_1", states[0].GetSessionId())
	assert.Equal(t, int32(50), states[0].GetOrder())
	assert.Equal(t, now.UnixMicro(), states[0].GetVersion())
	assert.True(t, proto.Equal(ci.view, states[0].GetView()))
	assert.Empty(t, r.States("ses_2"))
}

func TestRunRemovesAfterForgetWhatTheAppMayStillShow(t *testing.T) {
	git := &block{id: "git", view: view.Section("Git", "")}
	r := newRunner(t, git)
	_, err := r.Run(t.Context(), input())
	require.NoError(t, err)

	r.Forget("ses_1")
	git.view = nil
	states, err := r.Run(t.Context(), input())

	require.NoError(t, err)
	require.Len(t, states, 1)
	assert.Nil(t, states[0].GetView())
}

func TestABlockThatFailsOnTheFirstRunIsSentOnceItAnswers(t *testing.T) {
	git := &block{id: "git", err: errors.New("disk")}
	r := newRunner(t, git)
	_, err := r.Run(t.Context(), input())
	require.Error(t, err)

	git.err = nil
	states, err := r.Run(t.Context(), input())

	require.NoError(t, err)
	require.Len(t, states, 1)
	assert.Nil(t, states[0].GetView())
}

func TestRunEmitsOnlyWhatChanged(t *testing.T) {
	git := &block{id: "git", order: 1, view: view.Section("Git", "")}
	ci := &block{id: "ci", order: 2, view: view.Section("CI", "")}
	r := newRunner(t, git, ci)
	first, err := r.Run(t.Context(), input())
	require.NoError(t, err)
	require.Equal(t, []string{"git", "ci"}, ids(first))

	// An equal view built anew is no change.
	git.view = view.Section("Git", "")
	again, err := r.Run(t.Context(), input())
	require.NoError(t, err)
	assert.Empty(t, again)

	ci.view = view.Section("CI", "1 min")
	changed, err := r.Run(t.Context(), input())
	require.NoError(t, err)
	require.Equal(t, []string{"ci"}, ids(changed))
	assert.Greater(t, changed[0].GetVersion(), first[1].GetVersion(), "the version increases even when the clock stands still")
}

func TestRunRemovesABlockOnceWhenItEmpties(t *testing.T) {
	git := &block{id: "git", view: view.Section("Git", ""), requires: []module.Capability{module.CapabilityGit}}
	r := newRunner(t, git)
	_, err := r.Run(t.Context(), input(module.CapabilityGit))
	require.NoError(t, err)

	git.view = nil
	removed, err := r.Run(t.Context(), input(module.CapabilityGit))
	require.NoError(t, err)
	require.Len(t, removed, 1)
	assert.Nil(t, removed[0].GetView())

	again, err := r.Run(t.Context(), input(module.CapabilityGit))
	require.NoError(t, err)
	assert.Empty(t, again)

	git.view = view.Section("Git", "")
	_, err = r.Run(t.Context(), input(module.CapabilityGit))
	require.NoError(t, err)
	inactive, err := r.Run(t.Context(), input())
	require.NoError(t, err)
	require.Len(t, inactive, 1, "a block that loses its capability disappears")
	assert.Nil(t, inactive[0].GetView())
}

func TestRunVersionsKeepIncreasingWhenABlockComesBack(t *testing.T) {
	git := &block{id: "git", view: view.Section("Git", "")}
	r := newRunner(t, git)
	var versions []int64
	run := func() *hubloov1.ModuleState {
		t.Helper()
		states, err := r.Run(t.Context(), input()) // the clock stands still
		require.NoError(t, err)
		require.Len(t, states, 1)
		versions = append(versions, states[0].GetVersion())
		return states[0]
	}

	run()
	git.view = nil
	assert.Nil(t, run().GetView())
	git.view = view.Section("Git", "")
	final := run()

	assert.NotNil(t, final.GetView())
	assert.Less(t, versions[0], versions[1])
	assert.Less(t, versions[1], versions[2])
}

func TestRunLeavesABlockWhoseSourceIsUnknownAsTheAppHoldsIt(t *testing.T) {
	usage := &block{id: "context", requires: []module.Capability{module.CapabilityContext}}
	git := &block{id: "git", requires: []module.Capability{module.CapabilityGit}}
	r := newRunner(t, usage, git)
	in := input(module.CapabilityGit)
	in.Unknown = []module.Capability{module.CapabilityContext}

	states, err := r.Run(t.Context(), in)
	require.NoError(t, err)
	require.Len(t, states, 1, "the context is neither computed nor removed")
	assert.Equal(t, "git", states[0].GetModuleId())

	usage.view = view.Section("Contexte", "")
	states, err = r.Run(t.Context(), input(module.CapabilityContext, module.CapabilityGit))
	require.NoError(t, err)
	require.Len(t, states, 1, "once known, the block is sent")
	assert.Equal(t, "context", states[0].GetModuleId())
}

func TestRunKeepsTheLastStateOfAFailingBlock(t *testing.T) {
	git := &block{id: "git", view: view.Section("Git", "")}
	ci := &block{id: "ci", view: view.Section("CI", "")}
	r := newRunner(t, git, ci)
	_, err := r.Run(t.Context(), input())
	require.NoError(t, err)

	git.err = errors.New("disk")
	ci.view = view.Section("CI", "now")
	states, err := r.Run(t.Context(), input())
	require.ErrorContains(t, err, "compute git: disk")
	assert.Equal(t, []string{"ci"}, ids(states))

	git.err = nil
	states, err = r.Run(t.Context(), input())
	require.NoError(t, err)
	assert.Empty(t, states, "the view the block shows again is the one it showed")
}

func TestRunKeepsTheSessionsApart(t *testing.T) {
	git := &block{id: "git", view: view.Section("Git", "")}
	r := newRunner(t, git)
	_, err := r.Run(t.Context(), input())
	require.NoError(t, err)

	other := input()
	other.SessionID = "ses_2"
	states, err := r.Run(t.Context(), other)
	require.NoError(t, err)
	assert.Len(t, states, 1)

	r.Forget("ses_1")
	states, err = r.Run(t.Context(), input())
	require.NoError(t, err)
	assert.Len(t, states, 1, "a forgotten session starts over")
}

// slow blocks while it computes for one session, as a git or a connector that hangs.
type slow struct {
	block
	session string
	entered chan struct{}
	release chan struct{}
}

func (s *slow) Compute(ctx context.Context, in module.Input) (*hubloov1.View, error) {
	if in.SessionID == s.session {
		close(s.entered)
		<-s.release
	}
	return s.block.Compute(ctx, in)
}

func TestASlowSessionHoldsUpNoOther(t *testing.T) {
	b := &slow{
		block:   block{id: "git", view: view.Section("Git", "")},
		session: "ses_A",
		entered: make(chan struct{}),
		release: make(chan struct{}),
	}
	r := newRunner(t, b)
	slowDone := make(chan error)
	go func() {
		in := input()
		in.SessionID = "ses_A"
		_, err := r.Run(t.Context(), in)
		slowDone <- err
	}()
	<-b.entered

	otherDone := make(chan []*hubloov1.ModuleState)
	go func() {
		in := input()
		in.SessionID = "ses_B"
		states, _ := r.Run(t.Context(), in)
		otherDone <- states
	}()
	select {
	case states := <-otherDone:
		assert.Len(t, states, 1)
	case <-time.After(5 * time.Second):
		t.Fatal("the run of another session waited for the slow one")
	}
	r.Forget("ses_B")

	close(b.release)
	require.NoError(t, <-slowDone)
}

func TestActionRunsTheActionOfAnActiveBlock(t *testing.T) {
	a := &actor{block: block{id: "ci", requires: []module.Capability{module.CapabilityChecks}}}
	plain := &block{id: "git"}
	r := newRunner(t, a, plain)

	require.NoError(t, r.Action(t.Context(), input(module.CapabilityChecks), "ci", "refresh"))
	assert.Equal(t, []string{"ses_1/refresh"}, a.ran)

	require.ErrorIs(t, r.Action(t.Context(), input(module.CapabilityChecks), "ci", "rerun"), module.ErrActionNotFound)
	require.ErrorIs(t, r.Action(t.Context(), input(), "ci", "refresh"), module.ErrModuleNotFound)
	require.ErrorIs(t, r.Action(t.Context(), input(), "nothing", "refresh"), module.ErrModuleNotFound)
	require.ErrorIs(t, r.Action(t.Context(), input(), "git", "refresh"), module.ErrActionNotFound)
}

func TestRegistryOrdersTheBlocks(t *testing.T) {
	registry, err := module.NewRegistry(module.RegistryParams{Blocks: []module.Block{
		&block{id: "b", order: 2}, &block{id: "z", order: 1}, &block{id: "a", order: 2},
	}})
	require.NoError(t, err)

	var got []string
	for _, b := range registry.Blocks() {
		got = append(got, b.ID())
	}
	assert.Equal(t, []string{"z", "a", "b"}, got)
	found, ok := registry.Block("a")
	assert.True(t, ok)
	assert.Equal(t, "a", found.ID())
	_, ok = registry.Block("nothing")
	assert.False(t, ok)
}

func TestRegistryRefusesTwoBlocksOfOneIdentifier(t *testing.T) {
	_, err := module.NewRegistry(module.RegistryParams{Blocks: []module.Block{&block{id: "git"}, &block{id: "git"}}})

	require.ErrorIs(t, err, module.ErrDuplicateModule)
}

func TestInputHasEveryCapability(t *testing.T) {
	in := input(module.CapabilityGit, module.CapabilityChecks)

	assert.True(t, in.Has())
	assert.True(t, in.Has(module.CapabilityGit, module.CapabilityChecks))
	assert.False(t, in.Has(module.CapabilityGit, module.CapabilityTasks))
}

func TestInputKnowsWhatIsNotUnknown(t *testing.T) {
	in := module.Input{Unknown: []module.Capability{module.CapabilityTasks}}
	assert.True(t, in.Knows(module.CapabilityGit))
	assert.False(t, in.Knows(module.CapabilityGit, module.CapabilityTasks))
}

func TestFxCollectsTheBlocks(t *testing.T) {
	var r module.Runner
	app := fxtest.New(t,
		module.Module,
		fx.Provide(module.AsBlock(func() *block { return &block{id: "git", view: view.Section("Git", "")} })),
		fx.Populate(&r),
	)
	app.RequireStart()
	defer app.RequireStop()

	states, err := r.Run(t.Context(), input())
	require.NoError(t, err)
	assert.Equal(t, []string{"git"}, ids(states))
}
