// Package codetour is the card of the tool code_tour: a walk through code, one step at a time.
// Each step points at lines of a file of the worksite, which Build reads through the Site, so that
// the card shows the code as the file held it when the agent showed the card, with its numbers.
package codetour

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"path"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool code_tour in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-codetour", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the tour holds.
	MaxTitleLength = 120
	// MaxSteps is the most steps a tour holds.
	MaxSteps = 12
	// MaxStepTitleLength is the most characters the title of a step holds.
	MaxStepTitleLength = 120
	// MaxPathLength is the most characters the path of a step holds.
	MaxPathLength = 1000
	// MaxNoteLength is the most characters the note of a step holds.
	MaxNoteLength = 1000
	// MaxStepLines is the most lines a step points at.
	MaxStepLines = 30
	// ContextLines is how many lines a step shows before and after those it points at, when the
	// file holds them.
	ContextLines = 2
	// MaxLineLength is the most characters a line of code keeps: past it, the line is cut and ends
	// with an ellipsis, so that a minified file cannot swell the card.
	MaxLineLength = 400
)

// New returns the tool code_tour, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives code_tour.
type input struct {
	Title string `json:"title"`
	Steps []step `json:"steps"`
}

// step is one step of the input, as the agent writes it.
type step struct {
	Title     string `json:"title"`
	Path      string `json:"path"`
	StartLine int    `json:"start_line"`
	EndLine   int    `json:"end_line"`
	Note      string `json:"note"`
}

// kind is the Kind of the cards of code_tour.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "code_tour",
		Description: "Shows a card that walks the user through code one step at a time: each step points at " +
			"lines of a file of the worksite, which the card shows with their numbers as the file holds them " +
			"now, and says what they do. Use it to explain how a flow, a feature or a fix runs across files, " +
			"rather than quoting code in prose; the user steps through it at their own pace.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the tour explains, in a few words.","minLength":1,"maxLength":120},` +
			`"steps":{"type":"array","description":"The steps, in the order to take them.","minItems":1,"maxItems":12,` +
			`"items":{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the step shows, in a few words.","minLength":1,"maxLength":120},` +
			`"path":{"type":"string","description":"The file, relative to the worksite.","minLength":1,"maxLength":1000},` +
			`"start_line":{"type":"integer","description":"The first line to point at, counted from 1.","minimum":1},` +
			`"end_line":{"type":"integer","description":"The last line to point at, at most 30 lines from start_line; start_line when omitted.","minimum":1},` +
			`"note":{"type":"string","description":"What those lines do, in plain text.","minLength":1,"maxLength":1000}},` +
			`"required":["title","path","start_line","note"],"additionalProperties":false}}},` +
			`"required":["title","steps"],"additionalProperties":false}`),
	}
}

func (kind) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	if len(in.Steps) == 0 || len(in.Steps) > MaxSteps {
		return card.Draft{}, card.Invalid("the tour needs 1 to %d steps, not %d", MaxSteps, len(in.Steps))
	}
	files := files{site: site, read: map[string][]string{}}
	body := &hubloov1.CodeTourCard{}
	lines := make([]string, 0, len(in.Steps))
	for i, s := range in.Steps {
		built, err := buildStep(ctx, files, s)
		if err != nil {
			return card.Draft{}, fmt.Errorf("step %d: %w", i+1, err)
		}
		body.Steps = append(body.Steps, built)
		lines = append(lines, fmt.Sprintf("%d. %s (%s)\n%s", i+1, built.GetTitle(), place(built), built.GetNote()))
	}
	return card.Draft{
		Title:    title,
		Fallback: strings.Join(lines, "\n"),
		Symbol:   "map",
		Body:     card.Body{CodeTour: body},
	}, nil
}

// buildStep checks s and makes its message, with the lines it shows read from the file.
func buildStep(ctx context.Context, files files, s step) (*hubloov1.CodeTourStep, error) {
	title, err := card.Required("title", s.Title, MaxStepTitleLength)
	if err != nil {
		return nil, err
	}
	p, err := card.Required("path", s.Path, MaxPathLength)
	if err != nil {
		return nil, err
	}
	p = path.Clean(p)
	note, err := card.Required("note", s.Note, MaxNoteLength)
	if err != nil {
		return nil, err
	}
	start, end := s.StartLine, s.EndLine
	if end == 0 {
		end = start
	}
	switch {
	case start < 1:
		return nil, card.Invalid("the start_line is %d, not a line counted from 1", start)
	case end < start:
		return nil, card.Invalid("the end_line %d comes before the start_line %d", end, start)
	case end-start+1 > MaxStepLines:
		return nil, card.Invalid("a step points at most at %d lines, not %d", MaxStepLines, end-start+1)
	}
	all, err := files.lines(ctx, p)
	if err != nil {
		return nil, err
	}
	if end > len(all) {
		return nil, card.Invalid("the file %q has %d lines, so it has no line %d", p, len(all), end)
	}
	first := max(start-ContextLines, 1)
	last := min(end+ContextLines, len(all))
	return &hubloov1.CodeTourStep{
		Title:     title,
		Path:      p,
		StartLine: int32(start), //nolint:gosec // bounded by the lines of the file
		EndLine:   int32(end),   //nolint:gosec // bounded by the lines of the file
		Note:      note,
		Lines:     slices.Clone(all[first-1 : last]),
		FirstLine: int32(first), //nolint:gosec // bounded by the lines of the file
	}, nil
}

// place is where a step points, as path:line or path:first-last.
func place(s *hubloov1.CodeTourStep) string {
	lines := strconv.Itoa(int(s.GetStartLine()))
	if s.GetEndLine() != s.GetStartLine() {
		lines += "-" + strconv.Itoa(int(s.GetEndLine()))
	}
	return s.GetPath() + ":" + lines
}

// files reads the files of the steps through the site, each once, however many steps show it.
type files struct {
	site card.Site
	read map[string][]string
}

// lines returns the lines of the text file at p, each cut to MaxLineLength characters.
func (f files) lines(ctx context.Context, p string) ([]string, error) {
	if lines, ok := f.read[p]; ok {
		return lines, nil
	}
	data, err := f.site.Read(ctx, p, card.MaxReadBytes)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return nil, card.Invalid("no file %q in the worksite", p)
	case err != nil:
		return nil, err
	case !utf8.Valid(data) || bytes.IndexByte(data, 0) >= 0:
		return nil, card.Invalid("the file %q is not text", p)
	}
	content := strings.TrimSuffix(string(data), "\n")
	var lines []string
	if content != "" {
		lines = strings.Split(content, "\n")
	}
	for i, line := range lines {
		line = strings.TrimSuffix(line, "\r")
		if !text.Fits(line, MaxLineLength) {
			line = text.Head(line, MaxLineLength-1) + "…"
		}
		lines[i] = line
	}
	f.read[p] = lines
	return lines, nil
}
