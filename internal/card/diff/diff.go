// Package diff is the card of the tool show_diff: a guided review of the changes of the worksite, a
// few excerpts of its diff with a note of the agent under each. The lines of an excerpt come from
// Site.Diff, never from the text of the agent, so the card shows the code as git sees it.
package diff

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"path"
	"path/filepath"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool show_diff in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-diff", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the card holds.
	MaxTitleLength = 120
	// MaxExcerpts is the most excerpts a card holds.
	MaxExcerpts = 6
	// MaxPathLength is the most characters the path of an excerpt holds.
	MaxPathLength = 1000
	// MaxNoteLength is the most characters the note of an excerpt holds.
	MaxNoteLength = 500
	// MaxExcerptLines is the most lines of the diff an excerpt shows, gaps included: an excerpt
	// points at a change to read, and a longer one is better split.
	MaxExcerptLines = 40
	// MaxLineLength is the most characters a line of an excerpt keeps: the card shows the start of
	// a line alone, and a minified file would otherwise weigh its whole line.
	MaxLineLength = 500
)

// New returns the tool show_diff, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives show_diff.
type input struct {
	Title    string    `json:"title"`
	Excerpts []excerpt `json:"excerpts"`
}

// excerpt is one excerpt of the input, as the agent writes it: a file, the lines to show and a
// note.
type excerpt struct {
	Path  string `json:"path"`
	Lines []int  `json:"lines"`
	Note  string `json:"note"`
}

// wanted is an excerpt of the input once checked: the cleaned path, the range of lines, zero for
// the whole diff of the file, and the trimmed note.
type wanted struct {
	path     string
	from, to int
	note     string
}

// kind is the Kind of the cards of show_diff.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "show_diff",
		Description: "Shows a card that walks the user through your changes: a few excerpts of the diff of " +
			"the worksite, each the lines of one changed file with your note under it, and the size of the " +
			"whole change. The lines come from git, so give the file and the lines, never the code. Use it " +
			"at the end of a large change or before a pull request, to point at the few places worth " +
			"reading, rather than quoting code in prose. An excerpt shows at most 40 lines of the diff.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the review is about, a few words.","minLength":1,"maxLength":120},` +
			`"excerpts":{"type":"array","description":"The places to read, in the order to read them.","minItems":1,"maxItems":6,` +
			`"items":{"type":"object","properties":{` +
			`"path":{"type":"string","description":"The changed file, relative to the worksite.","minLength":1,"maxLength":1000},` +
			`"lines":{"type":"array","description":"The first and the last line to show, numbered in the file as it ` +
			`is now, or as it was for a deleted file; a removed line counts as the line that follows it. ` +
			`The whole diff of the file when omitted.","items":{"type":"integer","minimum":1},"minItems":2,"maxItems":2},` +
			`"note":{"type":"string","description":"What the user should see in the excerpt, in plain text.","maxLength":500}},` +
			`"required":["path"],"additionalProperties":false}}},` +
			`"required":["title","excerpts"],"additionalProperties":false}`),
	}
}

func (kind) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	if len(in.Excerpts) == 0 || len(in.Excerpts) > MaxExcerpts {
		return card.Draft{}, card.Invalid("the card needs 1 to %d excerpts, not %d", MaxExcerpts, len(in.Excerpts))
	}
	wants := make([]wanted, 0, len(in.Excerpts))
	for i, e := range in.Excerpts {
		w, err := check(e)
		if err != nil {
			return card.Draft{}, fmt.Errorf("excerpt %d: %w", i+1, err)
		}
		wants = append(wants, w)
	}
	files, err := changedFiles(ctx, site, wants)
	if err != nil {
		return card.Draft{}, err
	}
	body := &hubloov1.DiffCard{ChangedFiles: clamp(len(files.all)), Truncated: files.truncated}
	var added, removed int
	for _, f := range files.all {
		added, removed = added+f.Added, removed+f.Removed
	}
	body.Added, body.Removed = clamp(added), clamp(removed)
	for i, w := range wants {
		built, err := buildExcerpt(w, files.byPath)
		if err != nil {
			return card.Draft{}, fmt.Errorf("excerpt %d: %w", i+1, err)
		}
		body.Excerpts = append(body.Excerpts, built)
	}
	return card.Draft{
		Title:    title,
		Fallback: fallback(body),
		Symbol:   "plusminus",
		Body:     card.Body{Diff: body},
	}, nil
}

// check checks the excerpt e of the input, before git is read.
func check(e excerpt) (wanted, error) {
	p, err := card.Required("path", e.Path, MaxPathLength)
	if err != nil {
		return wanted{}, err
	}
	p = path.Clean(filepath.ToSlash(p))
	if !filepath.IsLocal(p) {
		return wanted{}, card.Invalid("the path %q leaves the worksite: name a file relative to it", e.Path)
	}
	note := strings.TrimSpace(e.Note)
	if !text.Fits(note, MaxNoteLength) {
		return wanted{}, card.Invalid("the note has more than %d characters", MaxNoteLength)
	}
	w := wanted{path: p, note: note}
	switch {
	case e.Lines == nil:
	case len(e.Lines) != 2:
		return wanted{}, card.Invalid("the lines are the first and the last line to show, as [40, 52], not %d numbers",
			len(e.Lines))
	case e.Lines[0] < 1 || e.Lines[1] < e.Lines[0]:
		return wanted{}, card.Invalid("the lines %d to %d are no range of a file: the first is 1 at least, and the "+
			"last no less than the first", e.Lines[0], e.Lines[1])
	default:
		w.from, w.to = e.Lines[0], e.Lines[1]
	}
	return w, nil
}

// changes is what the card reads of the changes of the worksite.
type changes struct {
	// all are the changed files git lists for the whole worksite.
	all []card.FileChange
	// truncated tells that git stopped listing: the worksite may hold more changed files.
	truncated bool
	// byPath are the changed files read, by their path: those of all, and the files of the
	// excerpts read apart once git stopped listing.
	byPath map[string]card.FileChange
}

// changedFiles reads the changes of the worksite, and those of the files of wants that its list
// leaves out once git stopped listing.
func changedFiles(ctx context.Context, site card.Site, wants []wanted) (changes, error) {
	all, truncated, err := diffOf(ctx, site)
	if err != nil {
		return changes{}, err
	}
	out := changes{all: all, truncated: truncated, byPath: map[string]card.FileChange{}}
	for _, f := range all {
		out.byPath[f.Path] = f
	}
	var missing []string
	for _, w := range wants {
		if _, ok := out.byPath[w.path]; !ok && truncated {
			missing = append(missing, w.path)
		}
	}
	if len(missing) == 0 {
		return out, nil
	}
	more, _, err := diffOf(ctx, site, missing...)
	if err != nil {
		return changes{}, err
	}
	for _, f := range more {
		out.byPath[f.Path] = f
	}
	return out, nil
}

// diffOf is where the card reads Site.Diff: the changes of paths, or of the whole worksite, and
// whether git stopped listing them.
func diffOf(ctx context.Context, site card.Site, paths ...string) ([]card.FileChange, bool, error) {
	changes, err := site.Diff(ctx, paths...)
	if err != nil {
		return nil, false, fmt.Errorf("read the changes of the worksite: %w", err)
	}
	return changes.Files, changes.Truncated, nil
}

// buildExcerpt makes the excerpt w names, from the change of its file among files.
func buildExcerpt(w wanted, files map[string]card.FileChange) (*hubloov1.DiffExcerpt, error) {
	f, ok := files[w.path]
	if !ok {
		return nil, card.Invalid("the file %q has no change in the worksite", w.path)
	}
	parsed := parse(f.Diff)
	if len(parsed) == 0 {
		return nil, card.Invalid("the change of %q has no line to show: the file is binary, or only moved", w.path)
	}
	lines := parsed.all()
	if w.from > 0 {
		lines = parsed.cut(w.from, w.to)
		if !hasChange(lines) {
			return nil, card.Invalid("lines %d to %d of %q hold no changed line; its diff covers lines %s",
				w.from, w.to, w.path, parsed.ranges())
		}
	}
	if len(lines) > MaxExcerptLines {
		return nil, card.Invalid("the excerpt of %q makes %d lines of diff, past %d: name the lines of the change "+
			"to read, or split it in two excerpts; its diff covers lines %s",
			w.path, len(lines), MaxExcerptLines, parsed.ranges())
	}
	out := &hubloov1.DiffExcerpt{
		Path: w.path, Status: statuses[f.Status], Added: clamp(f.Added), Removed: clamp(f.Removed), Note: w.note,
	}
	for _, l := range lines {
		out.Lines = append(out.Lines, &hubloov1.DiffExcerptLine{
			Kind: l.kind, Text: l.text, OldNumber: clamp(l.old), NewNumber: clamp(l.new),
		})
	}
	return out, nil
}

// hasChange tells whether lines hold an added or a removed line.
func hasChange(lines []line) bool {
	for _, l := range lines {
		if l.kind == hubloov1.DiffLineKind_DIFF_LINE_KIND_ADDITION || l.kind == hubloov1.DiffLineKind_DIFF_LINE_KIND_REMOVAL {
			return true
		}
	}
	return false
}

// statuses are the statuses of a card.FileChange, by the status of an excerpt they stand for.
var statuses = map[string]hubloov1.DiffFileStatus{
	"modified":  hubloov1.DiffFileStatus_DIFF_FILE_STATUS_MODIFIED,
	"added":     hubloov1.DiffFileStatus_DIFF_FILE_STATUS_ADDED,
	"deleted":   hubloov1.DiffFileStatus_DIFF_FILE_STATUS_DELETED,
	"renamed":   hubloov1.DiffFileStatus_DIFF_FILE_STATUS_RENAMED,
	"untracked": hubloov1.DiffFileStatus_DIFF_FILE_STATUS_UNTRACKED,
}

// fallback is the plain text of the card body: the size of the change, then each excerpt as a
// unified diff under its file, with its note.
func fallback(body *hubloov1.DiffCard) string {
	var b strings.Builder
	files := "files"
	if body.GetChangedFiles() == 1 {
		files = "file"
	}
	if body.GetTruncated() {
		fmt.Fprintf(&b, "The change holds more files than git lists: %d %s listed, +%d -%d in them\n",
			body.GetChangedFiles(), files, body.GetAdded(), body.GetRemoved())
	} else {
		fmt.Fprintf(&b, "%d %s changed, +%d -%d\n", body.GetChangedFiles(), files, body.GetAdded(), body.GetRemoved())
	}
	for _, e := range body.GetExcerpts() {
		fmt.Fprintf(&b, "\n%s, +%d -%d\n", e.GetPath(), e.GetAdded(), e.GetRemoved())
		for _, l := range e.GetLines() {
			b.WriteString(signs[l.GetKind()] + l.GetText() + "\n")
		}
		if e.GetNote() != "" {
			b.WriteString(e.GetNote() + "\n")
		}
	}
	return strings.TrimSuffix(b.String(), "\n")
}

// signs are what starts each kind of line in the fallback, as in a unified diff.
var signs = map[hubloov1.DiffLineKind]string{
	hubloov1.DiffLineKind_DIFF_LINE_KIND_CONTEXT:  " ",
	hubloov1.DiffLineKind_DIFF_LINE_KIND_ADDITION: "+",
	hubloov1.DiffLineKind_DIFF_LINE_KIND_REMOVAL:  "-",
	hubloov1.DiffLineKind_DIFF_LINE_KIND_GAP:      "...",
}

// clamp returns n as an int32, the largest one past it.
func clamp(n int) int32 {
	return int32(min(n, math.MaxInt32)) //nolint:gosec // bounded just above
}
