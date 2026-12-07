// Package annotation is the card of the tool annotate_image: an image of the worksite the agent
// asks the user to mark up, with boxes, arrows, lines drawn by hand and words, each with its note.
// The agent reads the marks as text, the place of each in pixels of the image; no file is written.
package annotation

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool annotate_image in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-annotation", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxPromptLength is the most characters the prompt holds, the title of the card.
	MaxPromptLength = 120
	// MaxPathLength is the most characters the path of the image holds.
	MaxPathLength = 1000
	// MaxMarks is the most marks an answer holds.
	MaxMarks = 20
	// MaxPenPoints is the most points a line drawn by hand holds.
	MaxPenPoints = 500
	// MaxNoteLength is the most characters the note of a mark holds.
	MaxNoteLength = 500
)

// mediaTypes are the media types of the images a user marks up: those whose pixels the service
// measures, so that the place of a mark means the same to the app and to the agent.
var mediaTypes = map[string]bool{"image/png": true, "image/jpeg": true, "image/gif": true, "image/webp": true}

// New returns the tool annotate_image, which asks through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives annotate_image.
type input struct {
	Path   string `json:"path"`
	Prompt string `json:"prompt"`
}

// kind is the Kind of the cards of annotate_image.
type kind struct{}

var (
	_ card.Kind[input]   = kind{}
	_ card.Asking[input] = kind{}
)

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "annotate_image",
		Description: "Asks the user to mark up an image of the worksite with a card: boxes, arrows, lines " +
			"drawn by hand and words, each with a note, and waits for the marks. Use it when you need the " +
			"user to point at something on a screenshot, a mockup or a render, such as what looks wrong or " +
			"where something should go, rather than describe it in words. You read the marks as text: " +
			"each mark by its number, its place in pixels of the image from its top left corner, and the " +
			"note the user gave it. No annotated copy of the image is written.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"path":{"type":"string","description":"The image to mark up, relative to the worksite: a PNG, a JPEG, a GIF or a WebP.","minLength":1,"maxLength":1000},` +
			`"prompt":{"type":"string","description":"What to mark, in a few words, such as Circle what looks wrong.","minLength":1,"maxLength":120}},` +
			`"required":["path","prompt"],"additionalProperties":false}`),
	}
}

func (kind) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	prompt, err := card.Required("prompt", in.Prompt, MaxPromptLength)
	if err != nil {
		return card.Draft{}, err
	}
	path, err := card.Required("path", in.Path, MaxPathLength)
	if err != nil {
		return card.Draft{}, err
	}
	asset, err := site.Asset(ctx, path, 0)
	if err != nil {
		return card.Draft{}, fmt.Errorf("copy the image: %w", err)
	}
	if !mediaTypes[asset.GetMediaType()] {
		return card.Draft{}, card.Invalid("the image is not a PNG, a JPEG, a GIF or a WebP, the images the user marks up")
	}
	return card.Draft{
		Title:    prompt,
		Fallback: prompt + "\nImage: " + path,
		Symbol:   "pencil.tip.crop.circle",
		Assets:   []*hubloov1.CardAsset{asset},
		Body:     card.Body{Annotation: &hubloov1.AnnotationCard{AssetId: asset.GetAssetId(), Path: path}},
	}, nil
}

// Reply accepts the marks of the user and writes them for the agent, one line each, in the order
// they were drawn. It refuses an answer without marks, one of more than MaxMarks, and a mark of no
// known shape, of the wrong points, of no size, or that leaves the image.
func (kind) Reply(_ context.Context, c *hubloov1.Card, a *hubloov1.CardAnswer) (string, error) {
	answer, ok := a.GetAnswer().(*hubloov1.CardAnswer_Annotation)
	if !ok {
		return "", fmt.Errorf("%w: an annotation card takes marks", card.ErrInvalidAnswer)
	}
	marks := answer.Annotation.GetMarks()
	if len(marks) == 0 || len(marks) > MaxMarks {
		return "", fmt.Errorf("%w: an annotation holds 1 to %d marks, not %d", card.ErrInvalidAnswer, MaxMarks, len(marks))
	}
	bounds := frame(marks, sizeOf(c))
	unit := "marks"
	if len(marks) == 1 {
		unit = "mark"
	}
	image := "the image"
	if path := c.GetAnnotation().GetPath(); path != "" {
		image += " " + path
	}
	lines := []string{fmt.Sprintf("The user drew %d %s on %s, numbered in the order drawn, with their "+
		"places in pixels from its top left corner:", len(marks), unit, image)}
	for i, m := range marks {
		line, err := describe(m, bounds)
		if err != nil {
			return "", fmt.Errorf("%w: mark %d: %w", card.ErrInvalidAnswer, i+1, err)
		}
		lines = append(lines, fmt.Sprintf("%d. %s", i+1, line))
	}
	return strings.Join(lines, "\n"), nil
}

// size is the width and height of an image in pixels, zero when the service could not measure it.
type size struct{ width, height int32 }

// sizeOf returns the size of the image of c, as its asset gives it.
func sizeOf(c *hubloov1.Card) size {
	id := c.GetAnnotation().GetAssetId()
	for _, a := range c.GetAssets() {
		if a.GetAssetId() == id {
			return size{width: a.GetWidth(), height: a.GetHeight()}
		}
	}
	return size{}
}

// frame returns the size of the image the marks lie on: stored, the size of the pixels the asset
// gives, or that size turned a quarter when the marks fit only so. A photo whose orientation turns
// it shows, and is marked up, with its width and its height swapped.
func frame(marks []*hubloov1.AnnotationMark, stored size) size {
	if turned := (size{width: stored.height, height: stored.width}); !fits(marks, stored) && fits(marks, turned) {
		return turned
	}
	return stored
}

// fits tells whether every point of the marks lies on an image of size s.
func fits(marks []*hubloov1.AnnotationMark, s size) bool {
	for _, m := range marks {
		for _, p := range m.GetPoints() {
			if !s.contains(p) {
				return false
			}
		}
	}
	return true
}

// contains tells whether p lies on the image, edges included; a size the service could not measure
// bounds nothing but the negative coordinates.
func (s size) contains(p *hubloov1.AnnotationPoint) bool {
	switch {
	case p.GetX() < 0 || p.GetY() < 0:
		return false
	case s.width > 0 && p.GetX() > s.width, s.height > 0 && p.GetY() > s.height:
		return false
	}
	return true
}

// describe checks the mark m on an image of the size bounds and returns the line the agent reads of
// it. Its errors never quote the mark, which is the answer of the user.
func describe(m *hubloov1.AnnotationMark, bounds size) (string, error) {
	points := m.GetPoints()
	for _, p := range points {
		if !bounds.contains(p) {
			return "", errors.New("a point lies outside the image")
		}
	}
	// One line per mark: the line breaks of a note would split it.
	note := strings.Join(strings.Fields(m.GetNote()), " ")
	if !text.Fits(note, MaxNoteLength) {
		return "", fmt.Errorf("the note has more than %d characters", MaxNoteLength)
	}
	var line string
	switch m.GetShape() {
	case hubloov1.AnnotationShape_ANNOTATION_SHAPE_BOX:
		if len(points) != 2 {
			return "", errors.New("a box takes its two opposite corners")
		}
		low, high := span(points)
		if low.GetX() == high.GetX() || low.GetY() == high.GetY() {
			return "", errors.New("the box has no area")
		}
		line = "A box from " + at(low) + " to " + at(high)
	case hubloov1.AnnotationShape_ANNOTATION_SHAPE_ARROW:
		if len(points) != 2 {
			return "", errors.New("an arrow takes its tail and its head")
		}
		if points[0].GetX() == points[1].GetX() && points[0].GetY() == points[1].GetY() {
			return "", errors.New("the arrow has no length")
		}
		line = "An arrow from " + at(points[0]) + " pointing at " + at(points[1])
	case hubloov1.AnnotationShape_ANNOTATION_SHAPE_PEN:
		if len(points) < 2 || len(points) > MaxPenPoints {
			return "", fmt.Errorf("a line drawn by hand takes 2 to %d points", MaxPenPoints)
		}
		low, high := span(points)
		line = "A line drawn by hand from " + at(points[0]) + " to " + at(points[len(points)-1]) +
			", within the box from " + at(low) + " to " + at(high)
	case hubloov1.AnnotationShape_ANNOTATION_SHAPE_TEXT:
		if len(points) != 1 {
			return "", errors.New("a text takes the one point where it starts")
		}
		if note == "" {
			return "", errors.New("a text writes words")
		}
		return "Words written at " + at(points[0]) + ": " + note, nil
	case hubloov1.AnnotationShape_ANNOTATION_SHAPE_UNSPECIFIED:
		return "", errors.New("the mark has no shape")
	default:
		return "", errors.New("the shape of the mark is unknown")
	}
	if note != "" {
		line += ": " + note
	}
	return line, nil
}

// span returns the top left and the bottom right corners of the box that holds points.
func span(points []*hubloov1.AnnotationPoint) (low, high *hubloov1.AnnotationPoint) {
	low = &hubloov1.AnnotationPoint{X: points[0].GetX(), Y: points[0].GetY()}
	high = &hubloov1.AnnotationPoint{X: points[0].GetX(), Y: points[0].GetY()}
	for _, p := range points[1:] {
		low.X, low.Y = min(low.X, p.GetX()), min(low.Y, p.GetY())
		high.X, high.Y = max(high.X, p.GetX()), max(high.Y, p.GetY())
	}
	return low, high
}

// at writes the point p for the agent.
func at(p *hubloov1.AnnotationPoint) string {
	return fmt.Sprintf("(%d, %d)", p.GetX(), p.GetY())
}
