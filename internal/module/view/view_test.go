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
		"section":     view.Section("Git", "", row),
		"linked":      view.LinkedSection("GitHub Actions", "", "https://ci/runs/1", row),
		"row":         row,
		"progress":    view.ProgressRow(&hubloov1.ProgressRow{Label: "Semaine", Fraction: 0.38, Tone: hubloov1.Tone_TONE_WARNING}),
		"collapsible": view.CollapsibleList(1, "voir plus", row, row),
		"status":      view.StatusIcon(hubloov1.StatusKind_STATUS_KIND_RUNNING),
		"diff":        view.DiffStats(48, 24),
		"tile":        view.Tile(&hubloov1.Tile{Label: "Contexte", Value: "42", Unit: "%", Fraction: proto.Float64(0.42)}),
		"link":        view.ExternalLink("https://example.com", ""),
		"button": view.ActionButton(&hubloov1.ActionButton{
			ActionId: "rerun", Label: "Relancer", Style: hubloov1.ActionButtonStyle_ACTION_BUTTON_STYLE_PRIMARY,
			Disabled: true, Confirm: "Relancer les vérifications ?",
		}),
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
	assert.Empty(t, nodes["section"].GetSection().GetLink())
	assert.Equal(t, "https://ci/runs/1", nodes["linked"].GetSection().GetLink())
	assert.Equal(t, hubloov1.Tone_TONE_WARNING, nodes["progress"].GetProgressRow().GetTone())
	assert.InDelta(t, 0.42, nodes["tile"].GetTile().GetFraction(), 1e-9)
	assert.NotNil(t, nodes["tile"].GetTile().Fraction)
	assert.True(t, nodes["button"].GetActionButton().GetDisabled())
	assert.Equal(t, "Relancer les vérifications ?", nodes["button"].GetActionButton().GetConfirm())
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

func TestWebLinkKeepsOnlyWebPages(t *testing.T) {
	for link, want := range map[string]string{
		"https://github.com/hubloo/api/pull/1": "https://github.com/hubloo/api/pull/1",
		"http://ci/runs/1":                     "http://ci/runs/1",
		"HTTPS://GITHUB.COM/a":                 "HTTPS://GITHUB.COM/a",
		"javascript:alert(1)":                  "",
		"file:///etc/passwd":                   "",
		"/relative/path":                       "",
		"github.com/hubloo":                    "",
		"https://":                             "",
		"hubloo://open":                        "",
		"":                                     "",
		"%zz":                                  "",
	} {
		t.Run(link, func(t *testing.T) {
			assert.Equal(t, want, view.WebLink(link))
		})
	}
}

func TestEveryLinkOfAViewIsAWebPage(t *testing.T) {
	for _, bad := range []string{"javascript:alert(1)", "file:///etc/passwd", "/runs/1"} {
		t.Run(bad, func(t *testing.T) {
			assert.Empty(t, view.LinkedSection("CI", "", bad).GetSection().GetLink())
			assert.Empty(t, view.ExternalLink(bad, "Exécutions").GetExternalLink().GetUrl())
			assert.Empty(t, view.Row(&hubloov1.Row{Text: "PR", Link: bad}).GetRow().GetLink())
		})
	}
	assert.Equal(t, "https://ci/1", view.Row(&hubloov1.Row{Text: "e2e", Link: "https://ci/1"}).GetRow().GetLink())
}
