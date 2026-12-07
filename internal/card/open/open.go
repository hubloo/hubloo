// Package open is the card of the tool open: things the user opens with a click, a file of the
// worksite in its app, a file or a folder in the Finder, a terminal in a folder, a web page in the
// browser. The app opens them on the Mac of the session, never the agent: the card only names them.
package open

import (
	"cmp"
	"context"
	"encoding/json"
	"fmt"
	"path"
	"strings"
	"unicode"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool open in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-open", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the card holds.
	MaxTitleLength = 120
	// MaxTargets is the most targets a card holds.
	MaxTargets = 6
	// MaxPathLength is the most characters the path of a target holds, the PATH_MAX of macOS.
	MaxPathLength = 1024
)

// The kinds of targets, as the agent names them.
const (
	kindFile     = "file"
	kindFinder   = "finder"
	kindTerminal = "terminal"
	kindURL      = "url"
)

// kinds are the kinds the agent names, by the kind they stand for.
var kinds = map[string]hubloov1.OpenTargetKind{
	kindFile:     hubloov1.OpenTargetKind_OPEN_TARGET_KIND_FILE,
	kindFinder:   hubloov1.OpenTargetKind_OPEN_TARGET_KIND_FINDER,
	kindTerminal: hubloov1.OpenTargetKind_OPEN_TARGET_KIND_TERMINAL,
	kindURL:      hubloov1.OpenTargetKind_OPEN_TARGET_KIND_URL,
}

// New returns the tool open, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives open.
type input struct {
	Title   string   `json:"title"`
	Targets []target `json:"targets"`
}

// target is one thing to open, as the agent writes it.
type target struct {
	Kind  string `json:"kind"`
	Path  string `json:"path"`
	URL   string `json:"url"`
	Label string `json:"label"`
}

// kind is the Kind of the cards of open.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "open",
		Description: "Shows a card of things the user opens on their Mac with a click: a file of the " +
			"worksite in its app, a file or a folder in the Finder, a terminal in a folder, a web page " +
			"such as a dev server in the browser. Use it when you hand over work the user should look " +
			"at next, rather than paths and addresses in prose. You never open anything yourself: the " +
			"user clicks.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the targets are for, a few words, such as The build of the widget.","minLength":1,"maxLength":120},` +
			`"targets":{"type":"array","description":"What the user may open, in the order to show them.","minItems":1,"maxItems":6,` +
			`"items":{"type":"object","properties":{` +
			`"kind":{"type":"string","enum":["file","finder","terminal","url"],"description":"file opens a file of the ` +
			`worksite in the app the Mac opens it with; finder shows a file or a folder of the worksite in the Finder; ` +
			`terminal opens a terminal in a folder of the worksite; url opens a web page in the browser."},` +
			`"path":{"type":"string","description":"For file, finder and terminal: the path relative to the worksite, ` +
			`such as apps/mac/project.yml. finder and terminal take the worksite itself when it is omitted.","maxLength":1024},` +
			`"url":{"type":"string","description":"For url: the http or https address, such as http://localhost:5173.","maxLength":2000},` +
			`"label":{"type":"string","description":"What the target is, a few words; the app names it after its ` +
			`file or its host when it is omitted.","maxLength":80}},` +
			`"required":["kind"],"additionalProperties":false}}},` +
			`"required":["title","targets"],"additionalProperties":false}`),
	}
}

func (kind) Build(_ context.Context, _ card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	if len(in.Targets) == 0 || len(in.Targets) > MaxTargets {
		return card.Draft{}, card.Invalid("the card needs 1 to %d targets, not %d", MaxTargets, len(in.Targets))
	}
	body := &hubloov1.OpenCard{}
	lines := make([]string, 0, len(in.Targets))
	for i, t := range in.Targets {
		built, err := buildTarget(t)
		if err != nil {
			return card.Draft{}, fmt.Errorf("target %d: %w", i+1, err)
		}
		body.Targets = append(body.Targets, built)
		lines = append(lines, describe(built))
	}
	return card.Draft{
		Title:    title,
		Fallback: strings.Join(lines, "\n"),
		Symbol:   "arrow.up.forward.app",
		Body:     card.Body{Open: body},
	}, nil
}

// buildTarget checks t and makes its message.
func buildTarget(t target) (*hubloov1.OpenTarget, error) {
	k, ok := kinds[t.Kind]
	if !ok {
		return nil, card.Invalid("the kind %q is none of file, finder, terminal and url", t.Kind)
	}
	label := strings.TrimSpace(t.Label)
	if !text.Fits(label, card.MaxLinkLabelLength) {
		return nil, card.Invalid("the label has more than %d characters", card.MaxLinkLabelLength)
	}
	if k == hubloov1.OpenTargetKind_OPEN_TARGET_KIND_URL {
		if strings.TrimSpace(t.Path) != "" {
			return nil, card.Invalid("a url target takes no path")
		}
		// The label of the check stands in for the host the app shows when the agent gives none.
		link, err := card.Link(cmp.Or(label, "page"), strings.TrimSpace(t.URL))
		if err != nil {
			return nil, err
		}
		return &hubloov1.OpenTarget{Kind: k, Url: link.GetUrl(), Label: label}, nil
	}
	if strings.TrimSpace(t.URL) != "" {
		return nil, card.Invalid("a %s target takes no url", t.Kind)
	}
	p, err := sitePath(t.Path)
	if err != nil {
		return nil, err
	}
	if p == "" && k == hubloov1.OpenTargetKind_OPEN_TARGET_KIND_FILE {
		return nil, card.Invalid("a file target needs the path of its file")
	}
	return &hubloov1.OpenTarget{Kind: k, Path: p, Label: label}, nil
}

// sitePath returns p cleaned, a path relative to the worksite that stays in it, empty for the
// worksite itself. The app resolves it again from the folder of the session, through its links,
// as it opens it: refusing here tells the agent at once rather than the user at the click.
func sitePath(p string) (string, error) {
	p = strings.TrimSpace(p)
	switch {
	case !text.Fits(p, MaxPathLength):
		return "", card.Invalid("the path has more than %d characters", MaxPathLength)
	case strings.ContainsFunc(p, unicode.IsControl):
		return "", card.Invalid("the path holds a control character")
	case path.IsAbs(p) || strings.HasPrefix(p, "~"):
		return "", card.Invalid("the path %q is not relative to the worksite", p)
	}
	cleaned := path.Clean(p)
	switch {
	case cleaned == ".":
		return "", nil
	case cleaned == ".." || strings.HasPrefix(cleaned, "../"):
		return "", card.Invalid("the path %q leaves the worksite", p)
	}
	return cleaned, nil
}

// describe is the line of the fallback text of a target, in English, as the agent reads it again.
func describe(t *hubloov1.OpenTarget) string {
	where := cmp.Or(t.GetPath(), "the worksite")
	var line string
	switch t.GetKind() {
	case hubloov1.OpenTargetKind_OPEN_TARGET_KIND_FILE:
		line = "Open " + where
	case hubloov1.OpenTargetKind_OPEN_TARGET_KIND_FINDER:
		line = "Show " + where + " in the Finder"
	case hubloov1.OpenTargetKind_OPEN_TARGET_KIND_TERMINAL:
		line = "Open a terminal in " + where
	case hubloov1.OpenTargetKind_OPEN_TARGET_KIND_URL, hubloov1.OpenTargetKind_OPEN_TARGET_KIND_UNSPECIFIED:
		line = "Open " + t.GetUrl()
	}
	if t.GetLabel() == "" {
		return line
	}
	return t.GetLabel() + ": " + line
}
