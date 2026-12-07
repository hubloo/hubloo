// Package deck is the card of the tool present: slides the user reads one at a time in the
// conversation, or presents full screen in a window of their own. Each slide is Markdown laid out
// by one of a few layouts, with notes for the presenter; an image of a slide is copied from the
// worksite as an asset of the card.
package deck

import (
	"context"
	"encoding/json"
	"fmt"
	"path"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool present in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-deck", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the deck holds.
	MaxTitleLength = 120
	// MaxSlides is the most slides a deck holds.
	MaxSlides = 30
	// MaxMarkdownLength is the most characters the text or the aside of a slide holds: a slide
	// says little, and the reader reads it at a glance.
	MaxMarkdownLength = 1000
	// MaxNotesLength is the most characters the notes of a slide hold.
	MaxNotesLength = 2000
	// MaxFigures is the most figures a slide of figures holds, side by side.
	MaxFigures = 3
	// MaxFigureValueLength is the most characters a figure holds, drawn large.
	MaxFigureValueLength = 16
	// MaxFigureLabelLength is the most characters the label of a figure holds.
	MaxFigureLabelLength = 80
	// maxHeadlineLength is the most characters of a slide the fallback text writes.
	maxHeadlineLength = 120
)

// layouts are the layouts the agent names, by the layout they stand for.
var layouts = map[string]hubloov1.DeckLayout{
	"title":       hubloov1.DeckLayout_DECK_LAYOUT_TITLE,
	"content":     hubloov1.DeckLayout_DECK_LAYOUT_CONTENT,
	"two_columns": hubloov1.DeckLayout_DECK_LAYOUT_TWO_COLUMNS,
	"figures":     hubloov1.DeckLayout_DECK_LAYOUT_FIGURES,
	"image":       hubloov1.DeckLayout_DECK_LAYOUT_IMAGE,
}

// imageTypes are the media types of the images a slide shows: the raster images the app decodes.
// An SVG is left out, as a slide draws its image as pixels.
var imageTypes = map[string]bool{
	"image/png": true, "image/jpeg": true, "image/gif": true, "image/webp": true, "image/heic": true,
}

// imageExtensions are the extensions of the files imageTypes come in, which refuse another file
// before the site copies it.
var imageExtensions = map[string]bool{
	".png": true, ".jpg": true, ".jpeg": true, ".gif": true, ".webp": true, ".heic": true,
}

// New returns the tool present, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives present.
type input struct {
	Title  string  `json:"title"`
	Slides []slide `json:"slides"`
}

// slide is one slide of the input, as the agent writes it.
type slide struct {
	Layout   string   `json:"layout"`
	Markdown string   `json:"markdown"`
	Aside    string   `json:"aside"`
	Figures  []figure `json:"figures"`
	Image    string   `json:"image"`
	Notes    string   `json:"notes"`
}

// figure is a key figure of a slide of the input.
type figure struct {
	Value string `json:"value"`
	Label string `json:"label"`
}

// kind is the Kind of the cards of present.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "present",
		Description: "Shows a card with a short deck of slides: the user reads it one slide at a time in " +
			"the conversation, and can present it full screen with your notes. Use it when the user asks " +
			"for slides or a presentation, or to walk them through a change, a plan or a review they will " +
			"show to others; answer in prose otherwise. Write each slide in Markdown, a few lines, with a " +
			"layout: title, content, two_columns (text and an aside or an image), figures (up to 3 key " +
			"numbers) or image (a PNG, JPEG, GIF, WebP or HEIC file of the worksite).",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the deck is about, a few words.","minLength":1,"maxLength":120},` +
			`"slides":{"type":"array","description":"The slides, in the order to show them.","minItems":1,"maxItems":30,` +
			`"items":{"type":"object","properties":{` +
			`"layout":{"type":"string","enum":["title","content","two_columns","figures","image"],"description":"How the slide is laid out; content when omitted."},` +
			`"markdown":{"type":"string","description":"The text of the slide in Markdown, a heading and a few lines; optional on figures and image.","maxLength":1000},` +
			`"aside":{"type":"string","description":"The right column of a two_columns slide, in Markdown, when its image is not.","maxLength":1000},` +
			`"figures":{"type":"array","description":"The key figures of a figures slide, 1 to 3.","maxItems":3,` +
			`"items":{"type":"object","properties":{` +
			`"value":{"type":"string","description":"The figure as it reads, such as −62 %.","minLength":1,"maxLength":16},` +
			`"label":{"type":"string","description":"What it counts, a few words.","minLength":1,"maxLength":80}},` +
			`"required":["value","label"],"additionalProperties":false}},` +
			`"image":{"type":"string","description":"The image of an image slide, or the right column of a two_columns slide: a path relative to the worksite."},` +
			`"notes":{"type":"string","description":"What to say over the slide, in plain text: shown to the presenter, never on the slide.","maxLength":2000}},` +
			`"additionalProperties":false}}},` +
			`"required":["title","slides"],"additionalProperties":false}`),
	}
}

func (kind) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	if len(in.Slides) == 0 || len(in.Slides) > MaxSlides {
		return card.Draft{}, card.Invalid("the deck needs 1 to %d slides, not %d", MaxSlides, len(in.Slides))
	}
	// Every slide is checked before the images are copied, so that a text refused copies none.
	body := &hubloov1.DeckCard{}
	images := make([]string, len(in.Slides))
	lines := make([]string, 0, len(in.Slides))
	for i, s := range in.Slides {
		built, image, err := buildSlide(s)
		if err != nil {
			return card.Draft{}, fmt.Errorf("slide %d: %w", i+1, err)
		}
		body.Slides = append(body.Slides, built)
		images[i] = image
		lines = append(lines, fmt.Sprintf("%d. %s", i+1, headline(built, image)))
	}
	assets, err := copyImages(ctx, site, body.GetSlides(), images)
	if err != nil {
		return card.Draft{}, err
	}
	return card.Draft{
		Title:    title,
		Fallback: strings.Join(lines, "\n"),
		Symbol:   "play.rectangle",
		Body:     card.Body{Deck: body},
		Assets:   assets,
	}, nil
}

// buildSlide checks s and makes its message, without its image; it also returns the path of the
// image of s, empty for none, which copyImages copies once every slide is checked.
func buildSlide(s slide) (*hubloov1.DeckSlide, string, error) {
	layout, err := parseLayout(s.Layout)
	if err != nil {
		return nil, "", err
	}
	markdown, err := optional("text", s.Markdown, MaxMarkdownLength)
	if err != nil {
		return nil, "", err
	}
	aside, err := optional("aside", s.Aside, MaxMarkdownLength)
	if err != nil {
		return nil, "", err
	}
	notes, err := optional("notes", s.Notes, MaxNotesLength)
	if err != nil {
		return nil, "", err
	}
	image := strings.TrimSpace(s.Image)
	if image != "" && !imageExtensions[strings.ToLower(path.Ext(image))] {
		return nil, "", card.Invalid("the image %q is no PNG, JPEG, GIF, WebP or HEIC file", image)
	}
	if err := checkLayout(layout, markdown, aside, image, len(s.Figures)); err != nil {
		return nil, "", err
	}
	figures := make([]*hubloov1.DeckFigure, 0, len(s.Figures))
	for _, f := range s.Figures {
		value, err := card.Required("figure", f.Value, MaxFigureValueLength)
		if err != nil {
			return nil, "", err
		}
		label, err := card.Required("figure label", f.Label, MaxFigureLabelLength)
		if err != nil {
			return nil, "", err
		}
		figures = append(figures, &hubloov1.DeckFigure{Value: value, Label: label})
	}
	return &hubloov1.DeckSlide{
		Layout:   layout,
		Markdown: markdown,
		Aside:    aside,
		Figures:  figures,
		Notes:    notes,
	}, image, nil
}

// checkLayout refuses a slide whose content does not fit its layout: each layout has what it
// draws, and nothing it would leave out.
func checkLayout(layout hubloov1.DeckLayout, markdown, aside, image string, figures int) error {
	isTwoColumns := layout == hubloov1.DeckLayout_DECK_LAYOUT_TWO_COLUMNS
	isFigures := layout == hubloov1.DeckLayout_DECK_LAYOUT_FIGURES
	isImage := layout == hubloov1.DeckLayout_DECK_LAYOUT_IMAGE
	switch {
	case markdown == "" && !isFigures && !isImage:
		return card.Invalid("the text is empty")
	case aside != "" && !isTwoColumns:
		return card.Invalid("an aside belongs to a two_columns slide only")
	case figures > 0 && !isFigures:
		return card.Invalid("figures belong to a figures slide only")
	case image != "" && !isImage && !isTwoColumns:
		return card.Invalid("an image belongs to an image or a two_columns slide only")
	case isTwoColumns && (aside == "") == (image == ""):
		return card.Invalid("a two_columns slide takes an aside or an image on its right, exactly one of them")
	case isFigures && (figures == 0 || figures > MaxFigures):
		return card.Invalid("a figures slide needs 1 to %d figures, not %d", MaxFigures, figures)
	case isImage && image == "":
		return card.Invalid("an image slide needs its image")
	}
	return nil
}

// copyImages copies the images of the slides into the storage of the service, each path once,
// and sets the asset of each slide; it returns the assets, in the order of their first slide.
func copyImages(ctx context.Context, site card.Site, slides []*hubloov1.DeckSlide, images []string) (
	[]*hubloov1.CardAsset, error,
) {
	var assets []*hubloov1.CardAsset
	byPath := map[string]*hubloov1.CardAsset{}
	for i, image := range images {
		if image == "" {
			continue
		}
		key := path.Clean(image)
		asset, ok := byPath[key]
		if !ok {
			copied, err := site.Asset(ctx, image, 0)
			if err != nil {
				return nil, fmt.Errorf("slide %d: copy the image: %w", i+1, err)
			}
			if !imageTypes[copied.GetMediaType()] {
				return nil, card.Invalid("slide %d: the image %q holds %s, not a PNG, JPEG, GIF, WebP or HEIC image",
					i+1, image, copied.GetMediaType())
			}
			asset, byPath[key] = copied, copied
			assets = append(assets, copied)
		}
		slides[i].ImageAssetId = asset.GetAssetId()
	}
	return assets, nil
}

// optional returns value trimmed, and refuses it longer than maxLength characters; field names it
// for the agent.
func optional(field, value string, maxLength int) (string, error) {
	trimmed := strings.TrimSpace(value)
	if !text.Fits(trimmed, maxLength) {
		return "", card.Invalid("the %s has more than %d characters", field, maxLength)
	}
	return trimmed, nil
}

// parseLayout returns the layout named by s, content for an empty one.
func parseLayout(s string) (hubloov1.DeckLayout, error) {
	if s == "" {
		return hubloov1.DeckLayout_DECK_LAYOUT_CONTENT, nil
	}
	layout, ok := layouts[s]
	if !ok {
		return 0, card.Invalid("the layout %q is none of title, content, two_columns, figures and image", s)
	}
	return layout, nil
}

// headline is what the fallback text writes of the slide s whose image is at image: the first line
// of its text without the mark of its heading, quote or list, else its figures, else the name of
// its image.
func headline(s *hubloov1.DeckSlide, image string) string {
	for line := range strings.Lines(s.GetMarkdown()) {
		if plain := unmarked(line); plain != "" {
			return text.Head(plain, maxHeadlineLength)
		}
	}
	if len(s.GetFigures()) > 0 {
		parts := make([]string, 0, len(s.GetFigures()))
		for _, f := range s.GetFigures() {
			parts = append(parts, f.GetValue()+" "+f.GetLabel())
		}
		return strings.Join(parts, ", ")
	}
	return path.Base(image)
}

// unmarked returns a line of Markdown trimmed, without the mark of a heading, a quote or an item
// of a list that starts it.
func unmarked(line string) string {
	line = strings.TrimSpace(strings.TrimLeft(strings.TrimSpace(line), "#>"))
	for _, marker := range []string{"- ", "* ", "+ "} {
		if rest, ok := strings.CutPrefix(line, marker); ok {
			return strings.TrimSpace(rest)
		}
	}
	return line
}
