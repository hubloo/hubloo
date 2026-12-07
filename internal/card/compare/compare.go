// Package compare is the card of the tool compare_images: two images of the same size side by side,
// what a change starts from and what it gives.
package compare

import (
	"context"
	"encoding/json"
	"fmt"
	"path/filepath"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool compare_images in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-compare", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the comparison holds.
	MaxTitleLength = 120
	// MaxPathLength is the most characters the path of an image holds.
	MaxPathLength = 1024
	// MaxLabelLength is the most characters the label of an image holds.
	MaxLabelLength = 40
	// MaxCaptionLength is the most characters the caption holds.
	MaxCaptionLength = 300
)

// mediaTypes are the media types of the images a comparison takes: those whose size the service
// reads, so that Build can check that the two images have the same.
var mediaTypes = map[string]bool{"image/png": true, "image/jpeg": true, "image/gif": true, "image/webp": true}

// New returns the tool compare_images, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives compare_images.
type input struct {
	Title   string `json:"title"`
	Before  image  `json:"before"`
	After   image  `json:"after"`
	Caption string `json:"caption"`
}

// image is one of the two images of the input, as the agent names it.
type image struct {
	Path  string `json:"path"`
	Label string `json:"label"`
}

// side is one of the two images, as Build checked it.
type side struct {
	// name is how the fallback text and the errors name the side.
	name  string
	path  string
	label string
	asset *hubloov1.CardAsset
}

// kind is the Kind of the cards of compare_images.
type kind struct{}

var _ card.Kind[input] = kind{}

// imageSchema is the JSON schema of one image of the input, whose label defaults to fallback.
func imageSchema(description, fallback string) string {
	return `{"type":"object","description":"` + description + `","properties":{` +
		`"path":{"type":"string","description":"The path of a PNG, JPEG, GIF or WebP image, relative to the worksite.","minLength":1,"maxLength":1024},` +
		`"label":{"type":"string","description":"What the image shows, in a few words, such as main or the name of a branch; ` +
		fallback + ` when omitted.","maxLength":40}},` +
		`"required":["path"],"additionalProperties":false}`
}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "compare_images",
		Description: "Shows a card with two images side by side: what a change starts from and what it " +
			"gives, such as screenshots of a screen before and after a fix, or two renders of a chart. " +
			"Use it when the user should judge a visual change at a glance rather than read about it. " +
			"The two images must have the same size in pixels: take them at the same size and scale.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the comparison shows, a few words, such as Login button aligned.","minLength":1,"maxLength":120},` +
			`"before":` + imageSchema("The image the change starts from, drawn first.", "Before") + `,` +
			`"after":` + imageSchema("The image the change gives, drawn second.", "After") + `,` +
			`"caption":{"type":"string","description":"What changed between the two, in one or two plain sentences.","maxLength":300}},` +
			`"required":["title","before","after"],"additionalProperties":false}`),
	}
}

func (kind) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	caption := strings.TrimSpace(in.Caption)
	if !text.Fits(caption, MaxCaptionLength) {
		return card.Draft{}, card.Invalid("the caption has more than %d characters", MaxCaptionLength)
	}
	before, err := checkSide("before", in.Before)
	if err != nil {
		return card.Draft{}, err
	}
	after, err := checkSide("after", in.After)
	if err != nil {
		return card.Draft{}, err
	}
	if filepath.Clean(before.path) == filepath.Clean(after.path) {
		return card.Draft{}, card.Invalid("before and after are the same file, %q: give the images of both sides", before.path)
	}
	// The cheap checks come first: an asset is stored as soon as the site copies it.
	for _, s := range []*side{&before, &after} {
		if err := s.store(ctx, site); err != nil {
			return card.Draft{}, err
		}
	}
	if err := sameSize(before.asset, after.asset); err != nil {
		return card.Draft{}, err
	}
	lines := []string{before.line(), after.line()}
	if caption != "" {
		lines = append(lines, caption)
	}
	return card.Draft{
		Title:    title,
		Fallback: strings.Join(lines, "\n"),
		Symbol:   "square.split.2x1",
		Assets:   []*hubloov1.CardAsset{before.asset, after.asset},
		Body: card.Body{Compare: &hubloov1.CompareCard{
			Before:  &hubloov1.CompareImage{AssetId: before.asset.GetAssetId(), Label: before.label},
			After:   &hubloov1.CompareImage{AssetId: after.asset.GetAssetId(), Label: after.label},
			Caption: caption,
		}},
	}, nil
}

// checkSide checks the path and the label of the image of the side named name.
func checkSide(name string, in image) (side, error) {
	path, err := card.Required(name+" path", in.Path, MaxPathLength)
	if err != nil {
		return side{}, err
	}
	label := strings.TrimSpace(in.Label)
	if !text.Fits(label, MaxLabelLength) {
		return side{}, card.Invalid("the %s label has more than %d characters", name, MaxLabelLength)
	}
	return side{name: name, path: path, label: label}, nil
}

// store copies the image of s into the storage of the service, refusing a file that is not an image
// the comparison takes.
func (s *side) store(ctx context.Context, site card.Site) error {
	asset, err := site.Asset(ctx, s.path, 0)
	if err != nil {
		return fmt.Errorf("%s image %q: %w", s.name, s.path, err)
	}
	if !mediaTypes[asset.GetMediaType()] {
		return card.Invalid("the %s image %q is %s, not a PNG, JPEG, GIF or WebP image", s.name, s.path, asset.GetMediaType())
	}
	s.asset = asset
	return nil
}

// line is the line of the fallback text that names the image of s.
func (s *side) line() string {
	name := strings.ToUpper(s.name[:1]) + s.name[1:]
	if s.label != "" {
		name += " (" + s.label + ")"
	}
	return name + ": " + s.path
}

// sameSize refuses two images whose sizes differ, which a slider or an overlay could not line up.
// A size the service could not read is zero, and passes.
func sameSize(before, after *hubloov1.CardAsset) error {
	known := before.GetWidth() > 0 && before.GetHeight() > 0 && after.GetWidth() > 0 && after.GetHeight() > 0
	if !known || (before.GetWidth() == after.GetWidth() && before.GetHeight() == after.GetHeight()) {
		return nil
	}
	return card.Invalid("the images differ in size: before is %d×%d pixels, after %d×%d; give two images of the same size",
		before.GetWidth(), before.GetHeight(), after.GetWidth(), after.GetHeight())
}
