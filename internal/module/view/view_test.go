package view_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module/view"
)

func TestEveryNodeCarriesTheVersionOfTheCatalogue(t *testing.T) {
	row := view.Row(&hubloov1.Row{Text: "main"})
	nodes := map[string]*hubloov1.View{
		"section":      view.Section("Git", "", row),
		"row":          row,
		"progress":     view.ProgressRow("Semaine", 0.38, "38 %"),
		"collapsible":  view.CollapsibleList(1, "voir plus", row, row),
		"status":       view.StatusIcon(hubloov1.StatusKind_STATUS_KIND_RUNNING),
		"diff":         view.DiffStats(48, 24),
		"tile":         view.Tile("Durée", "12", "min"),
		"link":         view.ExternalLink("https://example.com", ""),
		"button":       view.ActionButton("rerun", "Relancer", hubloov1.ActionButtonStyle_ACTION_BUTTON_STYLE_PRIMARY),
		"stack":        view.Stack(row),
		"horizontally": view.HStack(true, row),
	}
	for name, node := range nodes {
		t.Run(name, func(t *testing.T) {
			assert.Equal(t, int32(view.ComponentVersion), node.GetComponentVersion())
			assert.NotNil(t, node.GetComponent())
		})
	}
	assert.Equal(t, "rerun", nodes["button"].GetActionButton().GetActionId())
	assert.True(t, nodes["horizontally"].GetHStack().GetDivided())
	assert.Equal(t, int32(24), nodes["diff"].GetDiffStats().GetRemoved())
	assert.Equal(t, "https://example.com", nodes["link"].GetExternalLink().GetUrl())
}

func TestCollapsibleListNeverShowsMoreThanItHolds(t *testing.T) {
	row := view.Row(&hubloov1.Row{Text: "main"})

	assert.Equal(t, int32(1), view.CollapsibleList(3, "", row).GetCollapsibleList().GetVisibleCount())
}

func TestFoldKeepsTheChildrenThatFit(t *testing.T) {
	rows := []*hubloov1.View{view.Row(&hubloov1.Row{Text: "a"}), view.Row(&hubloov1.Row{Text: "b"}), view.Row(&hubloov1.Row{Text: "c"})}

	assert.Equal(t, rows, view.Fold(3, "voir plus", rows))

	folded := view.Fold(2, "voir plus", rows)
	require.Len(t, folded, 1)
	list := folded[0].GetCollapsibleList()
	assert.Equal(t, int32(2), list.GetVisibleCount())
	assert.Equal(t, "voir plus", list.GetMoreLabel())
	assert.Len(t, list.GetChildren(), 3)
	assert.True(t, proto.Equal(rows[2], list.GetChildren()[2]))
}
