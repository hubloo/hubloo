// Package view builds the nodes of the declarative view language, each stamped with the version of
// the catalogue it needs.
package view

import (
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// ComponentVersion is the version of the catalogue of components these builders produce. It
// increases when a component gains a property an older app would render wrong.
const ComponentVersion = 1

func node(v *hubloov1.View) *hubloov1.View {
	v.ComponentVersion = ComponentVersion
	return v
}

// Section is a titled block with a text right of its title.
func Section(title, trailing string, children ...*hubloov1.View) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_Section{Section: &hubloov1.Section{
		Title: title, TrailingText: trailing, Children: children,
	}}})
}

// Row is a line.
func Row(row *hubloov1.Row) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_Row{Row: row}})
}

// ProgressRow is a thin bar between a label and its value.
func ProgressRow(label string, fraction float64, value string) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_ProgressRow{ProgressRow: &hubloov1.ProgressRow{
		Label: label, Fraction: fraction, ValueText: value,
	}}})
}

// CollapsibleList shows its first visible children and folds the others behind more.
func CollapsibleList(visible int, more string, children ...*hubloov1.View) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_CollapsibleList{CollapsibleList: &hubloov1.CollapsibleList{
		VisibleCount: int32(min(visible, len(children))), //nolint:gosec // bounded by the length of a slice
		Children:     children,
		MoreLabel:    more,
	}}})
}

// Fold returns the children as they are when they fit in visible, else one CollapsibleList of them.
func Fold(visible int, more string, children []*hubloov1.View) []*hubloov1.View {
	if len(children) <= visible {
		return children
	}
	return []*hubloov1.View{CollapsibleList(visible, more, children...)}
}

// StatusIcon is a state on its own.
func StatusIcon(kind hubloov1.StatusKind) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_StatusIcon{StatusIcon: &hubloov1.StatusIcon{Kind: kind}}})
}

// DiffStats are added and removed lines.
func DiffStats(added, removed int32) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_DiffStats{DiffStats: &hubloov1.DiffStats{
		Added: added, Removed: removed,
	}}})
}

// Tile is a labelled value with its unit.
func Tile(label, value, unit string) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_Tile{Tile: &hubloov1.Tile{
		Label: label, Value: value, Unit: unit,
	}}})
}

// ExternalLink opens a URL outside the app.
func ExternalLink(url, label string) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_ExternalLink{ExternalLink: &hubloov1.ExternalLink{
		Url: url, Label: label,
	}}})
}

// ActionButton runs an action of the module that holds it.
func ActionButton(actionID, label string, style hubloov1.ActionButtonStyle) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_ActionButton{ActionButton: &hubloov1.ActionButton{
		ActionId: actionID, Label: label, Style: style,
	}}})
}

// Stack lays its children out from top to bottom.
func Stack(children ...*hubloov1.View) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_Stack{Stack: &hubloov1.Stack{Children: children}}})
}

// HStack lays its children out from left to right, divided by thin separators when asked.
func HStack(divided bool, children ...*hubloov1.View) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_HStack{HStack: &hubloov1.HStack{
		Children: children, Divided: divided,
	}}})
}
