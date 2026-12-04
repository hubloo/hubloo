package builtin

import (
	"context"
	"fmt"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/view"
)

const (
	// worksiteVisible is how many rows of what runs in the worksite show before the list folds.
	worksiteVisible = 5
	// actionDiscard discards a worksite kept, with the work it keeps.
	actionDiscard = "discard"
)

// providerTitles are the titles of the blocks of the providers that have one of their own; another
// provider titles its block with its name.
var providerTitles = map[string]string{"colony": "Colony"}

// keptRow says why a worksite let go was kept; nil for one not kept.
func keptRow(kept module.WorksiteKept) *hubloov1.Row {
	switch kept {
	case module.WorksiteUnpushedWork:
		return &hubloov1.Row{
			Symbol: view.SymbolCommit, SymbolTone: hubloov1.Tone_TONE_WARNING, Text: "Gardé : commits non poussés",
		}
	case module.WorksiteUncommittedWork:
		return &hubloov1.Row{
			Symbol: view.SymbolDocument, SymbolTone: hubloov1.Tone_TONE_WARNING,
			Text: "Gardé : modifications non commitées",
		}
	case module.WorksiteNotKept:
	}
	return nil
}

type worksiteBlock struct{}

// NewWorksite returns the block of the worksite of a session, titled with its provider: its name
// and its branch, the commands it runs and those it waits to run, its processes and its devices.
// A worksite the session let go shows nothing, unless it was kept for the work it holds: the block
// then says why, and offers to discard it.
func NewWorksite() module.Block {
	return worksiteBlock{}
}

func (worksiteBlock) ID() string   { return "worksite" }
func (worksiteBlock) Order() int32 { return orderWorksite }
func (worksiteBlock) Requires() []module.Capability {
	return []module.Capability{module.CapabilityWorksite}
}

func (worksiteBlock) Compute(ctx context.Context, in module.Input) (*hubloov1.View, error) {
	if in.Worksite == nil {
		return nil, nil
	}
	w, err := in.Worksite.Worksite(ctx, in.SessionID)
	if err != nil {
		return nil, fmt.Errorf("read the worksite: %w", err)
	}
	kept := keptRow(w.Kept)
	if w.Provider == "" || w.Released && kept == nil {
		return nil, nil
	}
	var rows []*hubloov1.View
	if w.Name != "" {
		rows = append(rows, view.Row(&hubloov1.Row{Symbol: view.SymbolWorktree, Text: w.Name, Mono: true}))
	}
	if w.Branch != "" {
		rows = append(rows, view.Row(&hubloov1.Row{Symbol: view.SymbolBranch, Text: w.Branch, Mono: true}))
	}
	rows = append(rows, view.Fold(worksiteVisible, moreLabel, activityRows(in, w))...)
	if kept != nil {
		rows = append(rows, view.Row(kept), view.ActionButton(&hubloov1.ActionButton{
			ActionId: actionDiscard, Label: "Supprimer quand même",
			Style:   hubloov1.ActionButtonStyle_ACTION_BUTTON_STYLE_DESTRUCTIVE,
			Confirm: "Supprimer l'environnement et le travail qu'il garde ?",
		}))
	}
	if len(rows) == 0 {
		return nil, nil
	}
	return view.Section(providerTitle(w.Provider), "", rows...), nil
}

// activityRows are what runs in a worksite: the commands that run, those that wait with their
// place in the queue of the machine, the processes, then the devices.
func activityRows(in module.Input, w module.Worksite) []*hubloov1.View {
	var rows []*hubloov1.View
	for _, r := range w.Runs {
		if strings.TrimSpace(r.Command) == "" {
			continue
		}
		row := &hubloov1.Row{Text: r.Command, Mono: true}
		switch {
		case r.Waiting:
			row.Status = hubloov1.StatusKind_STATUS_KIND_PENDING
			if r.Place > 0 {
				row.TrailingValue = "#" + strconv.Itoa(r.Place)
			}
		default:
			row.Status = hubloov1.StatusKind_STATUS_KIND_RUNNING
			if !r.Since.IsZero() {
				row.TrailingValue = duration(in.Now.Sub(r.Since))
				row.TrailingSince = timestamppb.New(r.Since)
			}
		}
		rows = append(rows, view.Row(row))
	}
	for _, p := range w.Processes {
		if p.Name == "" {
			continue
		}
		row := &hubloov1.Row{Symbol: view.SymbolTerminal, Text: p.Name, Mono: true, Muted: true}
		if p.Running {
			row.Symbol, row.Status, row.Muted = "", hubloov1.StatusKind_STATUS_KIND_RUNNING, false
		}
		rows = append(rows, view.Row(row))
	}
	for _, d := range w.Devices {
		if d.Name != "" {
			rows = append(rows, view.Row(&hubloov1.Row{Symbol: view.SymbolMachine, Text: d.Name}))
		}
	}
	return rows
}

// Action discards the worksite of the session with the work it keeps; offered only while it is
// kept.
func (worksiteBlock) Action(ctx context.Context, in module.Input, actionID string) error {
	if actionID != actionDiscard || in.Worksite == nil {
		return module.ErrActionNotFound
	}
	w, err := in.Worksite.Worksite(ctx, in.SessionID)
	if err != nil {
		return fmt.Errorf("read the worksite: %w", err)
	}
	if keptRow(w.Kept) == nil {
		return fmt.Errorf("a worksite that keeps no work: %w", module.ErrActionNotFound)
	}
	if err := in.Worksite.Discard(ctx, in.SessionID); err != nil {
		return fmt.Errorf("discard the worksite: %w", err)
	}
	return nil
}

// providerTitle is the title of the block of a provider: its own, else its name capitalized.
func providerTitle(provider string) string {
	if title, ok := providerTitles[provider]; ok {
		return title
	}
	first, size := utf8.DecodeRuneInString(provider)
	return string(unicode.ToUpper(first)) + provider[size:]
}
