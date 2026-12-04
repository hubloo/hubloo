package builtin_test

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/builtin"
	"github.com/hubloo/hubloo/internal/module/view"
)

// env is the environment of Colony of the tests, on its branch.
func env(change func(w *module.Worksite)) *source {
	w := module.Worksite{Provider: "colony", Name: "ses-01abc", Branch: "hubloo/ses-01abc"}
	if change != nil {
		change(&w)
	}
	return &source{worksite: w}
}

var (
	envRow    = row(&hubloov1.Row{Symbol: view.SymbolWorktree, Text: "ses-01abc", Mono: true})
	branchRow = row(&hubloov1.Row{Symbol: view.SymbolBranch, Text: "hubloo/ses-01abc", Mono: true})
	discard   = view.ActionButton(&hubloov1.ActionButton{
		ActionId: "discard", Label: "Supprimer quand même",
		Style:   hubloov1.ActionButtonStyle_ACTION_BUTTON_STYLE_DESTRUCTIVE,
		Confirm: "Supprimer l'environnement et le travail qu'il garde ?",
	})
)

func running(command string) *hubloov1.View {
	return row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: command, Mono: true})
}

func TestWorksite(t *testing.T) {
	started := now.Add(-3 * time.Minute)
	runCases(t, builtin.NewWorksite(), []viewCase{
		{"the folder of the session", &source{}, nil},
		{"a worksite let go", env(func(w *module.Worksite) { w.Released = true }), nil},
		{"a worksite where nothing runs", env(nil), view.Section("Colony", "", envRow, branchRow)},
		{"what runs and waits", env(func(w *module.Worksite) {
			w.Runs = []module.WorksiteRun{
				{Command: "test", Since: started},
				{Command: "lint"},
				{Command: "build", Waiting: true, Place: 3},
				{Command: "e2e", Waiting: true},
				{Command: "  ", Waiting: true, Place: 1},
			}
		}), view.Section("Colony", "", envRow, branchRow,
			row(&hubloov1.Row{
				Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: "test", Mono: true, TrailingValue: "3 min",
				TrailingSince: timestamppb.New(started),
			}),
			running("lint"),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_PENDING, Text: "build", Mono: true, TrailingValue: "#3"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_PENDING, Text: "e2e", Mono: true}),
		)},
		{"its processes and its devices", env(func(w *module.Worksite) {
			w.Processes = []module.WorksiteProcess{{Name: "web", Running: true}, {Name: "worker"}, {}}
			w.Devices = []module.WorksiteDevice{{Name: "iPhone 17"}, {}}
		}), view.Section("Colony", "", envRow, branchRow,
			running("web"),
			row(&hubloov1.Row{Symbol: view.SymbolTerminal, Text: "worker", Mono: true, Muted: true}),
			row(&hubloov1.Row{Symbol: view.SymbolMachine, Text: "iPhone 17"}),
		)},
		{"more than five rows fold", env(func(w *module.Worksite) {
			for _, c := range []string{"a", "b", "c", "d", "e", "f"} {
				w.Runs = append(w.Runs, module.WorksiteRun{Command: c})
			}
		}), view.Section("Colony", "", envRow, branchRow, view.CollapsibleList(5, "voir plus",
			running("a"), running("b"), running("c"), running("d"), running("e"), running("f"),
		))},
		{"kept for its commits not pushed", env(func(w *module.Worksite) {
			w.Kept = module.WorksiteUnpushedWork
		}), view.Section("Colony", "", envRow, branchRow, row(&hubloov1.Row{
			Symbol: view.SymbolCommit, SymbolTone: hubloov1.Tone_TONE_WARNING, Text: "Gardé : commits non poussés",
		}), discard)},
		{"kept for its changes not committed", env(func(w *module.Worksite) {
			w.Kept, w.Released = module.WorksiteUncommittedWork, true
		}), view.Section("Colony", "", envRow, branchRow, row(&hubloov1.Row{
			Symbol: view.SymbolDocument, SymbolTone: hubloov1.Tone_TONE_WARNING,
			Text: "Gardé : modifications non commitées",
		}), discard)},
		{"a worksite with nothing to show", &source{worksite: module.Worksite{Provider: "sandbox"}}, nil},
		{"a provider without a title of its own", &source{worksite: module.Worksite{
			Provider: "sandbox", Name: "box-1",
		}}, view.Section("Sandbox", "", row(&hubloov1.Row{Symbol: view.SymbolWorktree, Text: "box-1", Mono: true}))},
	})
}

func TestWorksiteDiscardsOnlyAWorksiteKept(t *testing.T) {
	b := builtin.NewWorksite()
	actor, ok := b.(module.Actor)
	require.True(t, ok, "the block offers to discard")

	kept := env(func(w *module.Worksite) { w.Kept = module.WorksiteUnpushedWork })
	require.NoError(t, actor.Action(t.Context(), input(kept), "discard"))
	assert.Equal(t, 1, kept.discards)

	held := env(nil)
	require.ErrorIs(t, actor.Action(t.Context(), input(held), "discard"), module.ErrActionNotFound,
		"a worksite in use is never discarded")
	assert.Zero(t, held.discards)
	require.ErrorIs(t, actor.Action(t.Context(), input(kept), "push"), module.ErrActionNotFound)
	require.ErrorIs(t, actor.Action(t.Context(), module.Input{SessionID: "ses_1"}, "discard"), module.ErrActionNotFound)
	require.ErrorIs(t, actor.Action(t.Context(), input(&source{err: errDisk}), "discard"), errDisk)
	kept.discardErr = errDisk
	require.ErrorIs(t, actor.Action(t.Context(), input(kept), "discard"), errDisk)
}
