// Package filepreview is the card of the tool preview_file: a file the user does not read as text,
// a PDF or a font, which the app draws as a thumbnail from a copy of the file and opens in Quick
// Look. It takes no SVG: the app has no renderer of its own for one.
package filepreview

import (
	"context"
	"encoding/json"
	"path/filepath"
	"strconv"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool preview_file in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-filepreview", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxPathLength is the most characters the path of the file holds.
	MaxPathLength = 1024
	// MaxTitleLength is the most characters the title of the card holds.
	MaxTitleLength = 120
	// MaxPage is the highest page of a PDF the card shows.
	MaxPage = 10000
)

// mediaPDF is the media type of a PDF, the one kind of file that has pages.
const mediaPDF = "application/pdf"

// extensions are the extensions of the files the card previews. They are checked before the file
// is copied, so that a file of another kind is refused without taking room in the assets of the
// session.
var extensions = map[string]bool{".pdf": true, ".ttf": true, ".otf": true, ".woff2": true}

// mediaTypes are the media types the card previews, as the site tells them from the content of the
// file: a font named .ttf may hold an OpenType font, and is previewed all the same.
var mediaTypes = map[string]bool{
	mediaPDF: true, "font/ttf": true, "font/otf": true, "font/woff2": true,
}

// New returns the tool preview_file, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives preview_file.
type input struct {
	Path  string `json:"path"`
	Title string `json:"title"`
	Page  int32  `json:"page"`
}

// kind is the Kind of the cards of preview_file.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "preview_file",
		Description: "Shows a card with a preview of a file the user does not read as text: a PDF, at the " +
			"page you name, or a font (.ttf, .otf, .woff2). The app draws a thumbnail of the file as it is " +
			"now, which the user clicks to open in Quick Look. Use it to show a document or a font you " +
			"made or changed, rather than describe it.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"path":{"type":"string","description":"The file, relative to the worksite: a .pdf, a .ttf, a .otf or a .woff2.","minLength":1,"maxLength":1024},` +
			`"title":{"type":"string","description":"What the file is, in a few words; its path when omitted.","maxLength":120},` +
			`"page":{"type":"integer","description":"The page of a PDF the thumbnail shows, from 1; the first when omitted.","minimum":1,"maximum":10000}},` +
			`"required":["path"],"additionalProperties":false}`),
	}
}

func (kind) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	path, err := card.Required("path", in.Path, MaxPathLength)
	if err != nil {
		return card.Draft{}, err
	}
	title := strings.TrimSpace(in.Title)
	ext := strings.ToLower(filepath.Ext(path))
	switch {
	case !text.Fits(title, MaxTitleLength):
		return card.Draft{}, card.Invalid("the title has more than %d characters", MaxTitleLength)
	case !extensions[ext]:
		return card.Draft{}, card.Invalid("%q is not a PDF or a font: preview a .pdf, a .ttf, a .otf or a .woff2", path)
	case in.Page < 0 || in.Page > MaxPage:
		return card.Draft{}, card.Invalid("the page is not between 1 and %d", MaxPage)
	case in.Page > 0 && ext != ".pdf":
		return card.Draft{}, card.Invalid("a page is for a PDF alone: leave it out for %q", path)
	}
	asset, err := site.Asset(ctx, path, 0)
	if err != nil {
		return card.Draft{}, err //nolint:wrapcheck // the error of the site, which card.AsTool reads
	}
	if media := asset.GetMediaType(); !mediaTypes[media] || (in.Page > 0 && media != mediaPDF) {
		return card.Draft{}, card.Invalid("%q holds %s, not the PDF or the font its name says", path, media)
	}
	if title == "" {
		title = path
	}
	fallback := path
	if in.Page > 0 {
		fallback += ", page " + strconv.Itoa(int(in.Page))
	}
	return card.Draft{
		Title:    title,
		Fallback: fallback,
		Symbol:   "doc.richtext",
		Assets:   []*hubloov1.CardAsset{asset},
		Body: card.Body{FilePreview: &hubloov1.FilePreviewCard{
			Path:    path,
			AssetId: asset.GetAssetId(),
			Page:    in.Page,
		}},
	}, nil
}
