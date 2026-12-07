// Package image is the card of the tool show_image: one image of the worksite, or a gallery of a
// few, which the app opens large on a click.
package image

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"path"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool show_image in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-image", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the card holds.
	MaxTitleLength = 120
	// MaxImages is the most images a card holds.
	MaxImages = 12
	// MaxPathLength is the most characters the path of an image holds.
	MaxPathLength = 1024
	// MaxCaptionLength is the most characters the caption of an image holds.
	MaxCaptionLength = 200
	// MaxImagesBytes is the most bytes the images of a card weigh together: the app holds them all
	// while the card shows.
	MaxImagesBytes = 50 << 20
)

// extensions are the extensions of the files the card takes: the images the rows of the app
// decode, which an SVG is not.
var extensions = map[string]bool{
	".png": true, ".jpg": true, ".jpeg": true, ".gif": true, ".webp": true, ".heic": true,
}

// New returns the tool show_image, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives show_image.
type input struct {
	Title  string    `json:"title"`
	Images []picture `json:"images"`
}

// picture is one image of the input, as the agent writes it.
type picture struct {
	Path    string `json:"path"`
	Caption string `json:"caption"`
}

// kind is the Kind of the cards of show_image.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "show_image",
		Description: "Shows a card with one image of the worksite, or a gallery of up to 12: a screenshot of " +
			"the screen you changed, a chart or a diagram you rendered, the icons you drew. The user sees " +
			"the image in the conversation and opens it large with a click. Use it whenever the user " +
			"should see an image rather than read about it. It takes PNG, JPEG, GIF, WebP and HEIC files, " +
			"up to 50 MB together; render an SVG to a PNG first.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the images show, a few words.","minLength":1,"maxLength":120},` +
			`"images":{"type":"array","description":"The images, in the order to show them.","minItems":1,"maxItems":12,` +
			`"items":{"type":"object","properties":{` +
			`"path":{"type":"string","description":"The file, relative to the worksite: PNG, JPEG, GIF, WebP or HEIC, never SVG.","minLength":1,"maxLength":1024},` +
			`"caption":{"type":"string","description":"What this image shows, a few words.","maxLength":200}},` +
			`"required":["path"],"additionalProperties":false}}},` +
			`"required":["title","images"],"additionalProperties":false}`),
	}
}

func (kind) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	if len(in.Images) == 0 || len(in.Images) > MaxImages {
		return card.Draft{}, card.Invalid("the card needs 1 to %d images, not %d", MaxImages, len(in.Images))
	}
	// Every image is checked before any is copied: the service keeps an asset it copied even when
	// the card that holds it is refused.
	checked := make([]picture, 0, len(in.Images))
	for i, p := range in.Images {
		c, err := check(p)
		if err != nil {
			return card.Draft{}, fmt.Errorf("image %d: %w", i+1, err)
		}
		checked = append(checked, c)
	}
	body := &hubloov1.ImageCard{}
	assets := make([]*hubloov1.CardAsset, 0, len(checked))
	lines := make([]string, 0, len(checked))
	left := int64(MaxImagesBytes)
	for i, p := range checked {
		// A limit of zero would read as the cap of the site.
		if left <= 0 {
			return card.Draft{}, card.Invalid("image %d: the images of a card weigh at most %d MB together",
				i+1, MaxImagesBytes>>20)
		}
		asset, err := site.Asset(ctx, p.Path, left)
		switch {
		case errors.Is(err, card.ErrAssetTooLarge) && left < card.MaxAssetBytes:
			return card.Draft{}, fmt.Errorf("image %d: %w; the images of a card weigh at most %d MB together",
				i+1, err, MaxImagesBytes>>20)
		case err != nil:
			return card.Draft{}, fmt.Errorf("image %d: %w", i+1, err)
		}
		left -= asset.GetSizeBytes()
		if !strings.HasPrefix(asset.GetMediaType(), "image/") {
			return card.Draft{}, card.Invalid("image %d: %s holds %s, not an image", i+1, p.Path, asset.GetMediaType())
		}
		assets = append(assets, asset)
		body.Images = append(body.Images, &hubloov1.ImageCardImage{AssetId: asset.GetAssetId(), Caption: p.Caption})
		lines = append(lines, line(p))
	}
	return card.Draft{
		Title:    title,
		Fallback: strings.Join(lines, "\n"),
		Symbol:   "photo",
		Body:     card.Body{Image: body},
		Assets:   assets,
	}, nil
}

// check returns p with its path and caption trimmed, refusing a path that names no image the app
// draws and a caption too long.
func check(p picture) (picture, error) {
	filePath, err := card.Required("path", p.Path, MaxPathLength)
	if err != nil {
		return picture{}, err
	}
	if !extensions[strings.ToLower(path.Ext(filePath))] {
		return picture{}, card.Invalid("%s is not a PNG, JPEG, GIF, WebP or HEIC file; render an SVG to a PNG first", filePath)
	}
	caption := strings.TrimSpace(p.Caption)
	if !text.Fits(caption, MaxCaptionLength) {
		return picture{}, card.Invalid("the caption has more than %d characters", MaxCaptionLength)
	}
	return picture{Path: filePath, Caption: caption}, nil
}

// line is what the fallback text says of an image: its path, and its caption after it.
func line(p picture) string {
	if p.Caption == "" {
		return p.Path
	}
	return p.Path + ": " + p.Caption
}
