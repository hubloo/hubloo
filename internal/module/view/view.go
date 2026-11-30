// Package view builds the nodes of the declarative view language, each stamped with the version of
// the catalogue it needs.
package view

import (
	"net/url"
	"strings"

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
	return LinkedSection(title, trailing, "", children...)
}

// LinkedSection is a titled block with a text right of its title and a ↗ to the page at link,
// dropped unless it is a web page.
func LinkedSection(title, trailing, link string, children ...*hubloov1.View) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_Section{Section: &hubloov1.Section{
		Title: title, TrailingText: trailing, Children: children, Link: WebLink(link),
	}}})
}

// Row is a line; its link is dropped unless it is a web page.
func Row(row *hubloov1.Row) *hubloov1.View {
	row.Link = WebLink(row.Link)
	return node(&hubloov1.View{Component: &hubloov1.View_Row{Row: row}})
}

// ProgressRow is a thin bar between a label and its value. Leave the value empty for a
// percentage: the app writes the fraction in the format of its language.
func ProgressRow(row *hubloov1.ProgressRow) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_ProgressRow{ProgressRow: row}})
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

// Tile is a labelled value with its unit, and a thin bar when its fraction is set.
func Tile(tile *hubloov1.Tile) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_Tile{Tile: tile}})
}

// ExternalLink opens a URL outside the app. A link that is not a web page is left empty, and the
// app hides it.
func ExternalLink(link, label string) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_ExternalLink{ExternalLink: &hubloov1.ExternalLink{
		Url: WebLink(link), Label: label,
	}}})
}

// ActionButton runs an action of the module that holds it.
func ActionButton(button *hubloov1.ActionButton) *hubloov1.View {
	return node(&hubloov1.View{Component: &hubloov1.View_ActionButton{ActionButton: button}})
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

// WebLink returns link when it is an absolute http or https URL with a host, else nothing: a view
// never opens a script, a file or another app.
func WebLink(link string) string {
	u, err := url.Parse(link)
	if err != nil || u.Host == "" {
		return ""
	}
	if scheme := strings.ToLower(u.Scheme); scheme != "http" && scheme != "https" {
		return ""
	}
	return link
}
