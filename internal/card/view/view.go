// Package view is the card of the tool show_view: a view the agent composes from the catalogue of
// components the modules draw the inspector with, and the buttons under it, whose click sends the
// agent a message.
package view

import (
	"context"
	"encoding/json"
	"fmt"
	"maps"
	"math"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	catalogue "github.com/hubloo/hubloo/internal/module/view"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool show_view in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-view", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the card, or of a section, holds.
	MaxTitleLength = 120
	// MaxKeyLength is the most characters the key of the card holds.
	MaxKeyLength = 64
	// MaxNodes is the most components a view holds, every level counted.
	MaxNodes = 120
	// MaxDepth is the most levels a view nests, its blocks the first.
	MaxDepth = 4
	// MaxTextLength is the most characters the text of a row holds.
	MaxTextLength = 200
	// MaxLabelLength is the most characters the label of a progress row or a tile holds.
	MaxLabelLength = 80
	// MaxValueLength is the most characters a short value holds: the value of a row, a progress
	// row or a tile, the text right of the title of a section, the code of a row.
	MaxValueLength = 60
	// MaxUnitLength is the most characters the unit of a tile holds.
	MaxUnitLength = 20
	// MaxMoreLabelLength is the most characters the line that unfolds a list holds.
	MaxMoreLabelLength = 40
	// MaxLineCount is the most lines a count of added or removed lines holds.
	MaxLineCount = math.MaxInt32
	// DefaultVisibleCount is how many children a folded list shows when the agent does not say.
	DefaultVisibleCount = 5
	// MaxActions is the most buttons a view card holds.
	MaxActions = 3
	// MaxActionLabelLength is the most characters the label of a button holds.
	MaxActionLabelLength = 40
	// MaxConfirmLength is the most characters the question a button asks before it acts holds.
	MaxConfirmLength = 200
)

var (
	// keyPattern is what a key of the card is written with.
	keyPattern = regexp.MustCompile(`^[A-Za-z0-9_.-]+$`)
	// actionIDPattern is what the identifier of a button is written with.
	actionIDPattern = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,39}$`)
)

// tones are the tones the agent names, by the tone they stand for.
var tones = map[string]hubloov1.Tone{
	"secondary": hubloov1.Tone_TONE_SECONDARY,
	"accent":    hubloov1.Tone_TONE_ACCENT,
	"success":   hubloov1.Tone_TONE_SUCCESS,
	"warning":   hubloov1.Tone_TONE_WARNING,
	"danger":    hubloov1.Tone_TONE_DANGER,
	"merged":    hubloov1.Tone_TONE_MERGED,
}

// statuses are the states the agent names, by the state they stand for.
var statuses = map[string]hubloov1.StatusKind{
	"pending":      hubloov1.StatusKind_STATUS_KIND_PENDING,
	"running":      hubloov1.StatusKind_STATUS_KIND_RUNNING,
	"succeeded":    hubloov1.StatusKind_STATUS_KIND_SUCCEEDED,
	"failed":       hubloov1.StatusKind_STATUS_KIND_FAILED,
	"cancelled":    hubloov1.StatusKind_STATUS_KIND_CANCELLED,
	"skipped":      hubloov1.StatusKind_STATUS_KIND_SKIPPED,
	"task_pending": hubloov1.StatusKind_STATUS_KIND_TASK_PENDING,
	"task_active":  hubloov1.StatusKind_STATUS_KIND_TASK_ACTIVE,
	"task_done":    hubloov1.StatusKind_STATUS_KIND_TASK_DONE,
}

// statusWords are the words the fallback text writes a state with, as its icon cannot be read.
var statusWords = map[hubloov1.StatusKind]string{
	hubloov1.StatusKind_STATUS_KIND_PENDING:      "pending",
	hubloov1.StatusKind_STATUS_KIND_RUNNING:      "running",
	hubloov1.StatusKind_STATUS_KIND_SUCCEEDED:    "succeeded",
	hubloov1.StatusKind_STATUS_KIND_FAILED:       "failed",
	hubloov1.StatusKind_STATUS_KIND_CANCELLED:    "cancelled",
	hubloov1.StatusKind_STATUS_KIND_SKIPPED:      "skipped",
	hubloov1.StatusKind_STATUS_KIND_TASK_PENDING: "to do",
	hubloov1.StatusKind_STATUS_KIND_TASK_ACTIVE:  "in progress",
	hubloov1.StatusKind_STATUS_KIND_TASK_DONE:    "done",
}

// styles are the emphases of a button the agent names, by the style they stand for.
var styles = map[string]hubloov1.ActionButtonStyle{
	"primary":     hubloov1.ActionButtonStyle_ACTION_BUTTON_STYLE_PRIMARY,
	"secondary":   hubloov1.ActionButtonStyle_ACTION_BUTTON_STYLE_SECONDARY,
	"destructive": hubloov1.ActionButtonStyle_ACTION_BUTTON_STYLE_DESTRUCTIVE,
}

// symbols are the symbols a row of the catalogue draws; the app draws no other.
var symbols = []string{
	catalogue.SymbolFolder, catalogue.SymbolBranch, catalogue.SymbolPullRequest, catalogue.SymbolMerged,
	catalogue.SymbolWorktree, catalogue.SymbolCommit, catalogue.SymbolCheckmark, catalogue.SymbolDocument,
	catalogue.SymbolRead, catalogue.SymbolTerminal, catalogue.SymbolGlobe, catalogue.SymbolPlug,
	catalogue.SymbolBook, catalogue.SymbolPhoto, catalogue.SymbolAgents, catalogue.SymbolPlan,
	catalogue.SymbolClock, catalogue.SymbolSearch, catalogue.SymbolSessions, catalogue.SymbolMachine,
}

// New returns the tool show_view, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives show_view.
type input struct {
	Title   string   `json:"title"`
	Key     string   `json:"key"`
	View    []node   `json:"view"`
	Actions []action `json:"actions"`
}

// node is one component of the view, as the agent writes it: exactly one of its fields is set.
type node struct {
	Section         *section         `json:"section"`
	Row             *row             `json:"row"`
	ProgressRow     *progressRow     `json:"progress_row"`
	CollapsibleList *collapsibleList `json:"collapsible_list"`
	StatusIcon      *statusIcon      `json:"status_icon"`
	DiffStats       *diffStats       `json:"diff_stats"`
	Tile            *tile            `json:"tile"`
	ExternalLink    *externalLink    `json:"external_link"`
	Stack           *stack           `json:"stack"`
	HStack          *hStack          `json:"h_stack"`
}

// section is a titled block of the input.
type section struct {
	Title        string `json:"title"`
	TrailingText string `json:"trailing_text"`
	Link         string `json:"link"`
	Children     []node `json:"children"`
}

// row is a line of the input.
type row struct {
	Symbol        string     `json:"symbol"`
	Status        string     `json:"status"`
	Code          string     `json:"code"`
	Text          string     `json:"text"`
	Mono          bool       `json:"mono"`
	Muted         bool       `json:"muted"`
	TrailingValue string     `json:"trailing_value"`
	TrailingTone  string     `json:"trailing_tone"`
	TrailingDiff  *diffStats `json:"trailing_diff"`
	Link          string     `json:"link"`
}

// progressRow is a bar of the input; its fraction is a pointer, as zero is a fraction.
type progressRow struct {
	Label     string   `json:"label"`
	Fraction  *float64 `json:"fraction"`
	ValueText string   `json:"value_text"`
	Tone      string   `json:"tone"`
}

// collapsibleList is a list of the input that folds its children past the first ones.
type collapsibleList struct {
	VisibleCount int    `json:"visible_count"`
	MoreLabel    string `json:"more_label"`
	Children     []node `json:"children"`
}

// statusIcon is a state of the input on its own.
type statusIcon struct {
	Status string `json:"status"`
}

// diffStats are added and removed lines of the input.
type diffStats struct {
	Added   int `json:"added"`
	Removed int `json:"removed"`
}

// tile is a labelled value of the input.
type tile struct {
	Label    string   `json:"label"`
	Value    string   `json:"value"`
	Unit     string   `json:"unit"`
	Fraction *float64 `json:"fraction"`
}

// externalLink is a link of the input.
type externalLink struct {
	Label string `json:"label"`
	URL   string `json:"url"`
}

// stack lays the children of the input out from top to bottom.
type stack struct {
	Children []node `json:"children"`
}

// hStack lays the children of the input out from left to right.
type hStack struct {
	Children []node `json:"children"`
	Divided  bool   `json:"divided"`
}

// action is a button of the input.
type action struct {
	ID      string `json:"id"`
	Label   string `json:"label"`
	Style   string `json:"style"`
	Confirm string `json:"confirm"`
}

// kind is the Kind of the cards of show_view.
type kind struct{}

var _ card.Kind[input] = kind{}

// inputSchema is the schema of the input. The nodes refer to one another, through $defs, and the
// enums come from the maps the input is read with, so the two never part.
var inputSchema = json.RawMessage(`{"type":"object","properties":{` +
	`"title":{"type":"string","description":"What the view shows, a few words.","minLength":1,"maxLength":120},` +
	`"key":{"type":"string","description":"A name for the card, such as migration. Show the view again with ` +
	`the same key to update that card in place rather than add one; omit it for a card shown once.",` +
	`"pattern":"^[A-Za-z0-9_.-]+$","maxLength":64},` +
	`"view":{"type":"array","description":"The blocks of the view, top to bottom. 120 components at most, ` +
	`nested 4 levels at most.","minItems":1,"items":{"$ref":"#/$defs/node"}},` +
	`"actions":{"type":"array","description":"Buttons under the view. A click sends you a message naming the ` +
	`button and does nothing else.","maxItems":3,"items":{"type":"object","properties":{` +
	`"id":{"type":"string","description":"Names the button within the card.","pattern":"^[a-z0-9][a-z0-9_-]{0,39}$"},` +
	`"label":{"type":"string","description":"The text of the button, a verb or two.","minLength":1,"maxLength":40},` +
	`"style":{"type":"string","enum":` + names(styles) + `,"description":"secondary when omitted; one primary at most."},` +
	`"confirm":{"type":"string","description":"A question the app asks before it sends the click, such as ` +
	`Pause the migration?","maxLength":200}},` +
	`"required":["id","label"],"additionalProperties":false}}},` +
	`"required":["title","view"],"additionalProperties":false,` +
	`"$defs":{` +
	`"node":{"type":"object","description":"One component: set exactly one of its properties.",` +
	`"minProperties":1,"maxProperties":1,"properties":{` +
	`"section":{"type":"object","description":"A block with a title.","properties":{` +
	`"title":{"type":"string","maxLength":120},` +
	`"trailing_text":{"type":"string","description":"Grey text right of the title, such as 34 / 120.","maxLength":60},` +
	`"link":{"type":"string","description":"An http or https page about the block, opened from its title."},` +
	`"children":{"$ref":"#/$defs/children"}},"required":["children"],"additionalProperties":false},` +
	`"row":{"type":"object","description":"A line: a symbol or a status, a text and a value on the right.","properties":{` +
	`"symbol":{"type":"string","enum":` + list(symbols) + `,"description":"The symbol before the text."},` +
	`"status":{"$ref":"#/$defs/status"},` +
	`"code":{"type":"string","description":"A short identifier before the text, such as the hash of a commit.","maxLength":60},` +
	`"text":{"type":"string","maxLength":200},` +
	`"mono":{"type":"boolean","description":"Set the text in a monospaced font, as a path or a table name."},` +
	`"muted":{"type":"boolean","description":"Step the line back in grey, as a task not started."},` +
	`"trailing_value":{"type":"string","description":"The value right of the line, such as 1.2M rows or 38 s.","maxLength":60},` +
	`"trailing_tone":{"$ref":"#/$defs/tone"},` +
	`"trailing_diff":{"$ref":"#/$defs/diff"},` +
	`"link":{"type":"string","description":"An http or https page the line opens."}},` +
	`"additionalProperties":false},` +
	`"progress_row":{"type":"object","description":"A thin bar between a label and its value.","properties":{` +
	`"label":{"type":"string","minLength":1,"maxLength":80},` +
	`"fraction":{"type":"number","minimum":0,"maximum":1},` +
	`"value_text":{"type":"string","description":"The value right of the bar, such as 34 / 120; the percentage when omitted.","maxLength":60},` +
	`"tone":{"$ref":"#/$defs/tone"}},"required":["label","fraction"],"additionalProperties":false},` +
	`"collapsible_list":{"type":"object","description":"Nodes folded past the first ones.","properties":{` +
	`"visible_count":{"type":"integer","minimum":1,"description":"How many show while folded; 5 when omitted."},` +
	`"more_label":{"type":"string","description":"The line that unfolds the list; the app counts the rest when omitted.","maxLength":40},` +
	`"children":{"$ref":"#/$defs/children"}},"required":["children"],"additionalProperties":false},` +
	`"status_icon":{"type":"object","description":"A status on its own.","properties":{` +
	`"status":{"$ref":"#/$defs/status"}},"required":["status"],"additionalProperties":false},` +
	`"diff_stats":{"$ref":"#/$defs/diff"},` +
	`"tile":{"type":"object","description":"A labelled figure, such as Rows copied 3.4 M.","properties":{` +
	`"label":{"type":"string","minLength":1,"maxLength":80},` +
	`"value":{"type":"string","minLength":1,"maxLength":60},` +
	`"unit":{"type":"string","maxLength":20},` +
	`"fraction":{"type":"number","minimum":0,"maximum":1,"description":"A thin bar under the value."}},` +
	`"required":["label","value"],"additionalProperties":false},` +
	`"external_link":{"type":"object","description":"A link to an http or https page.","properties":{` +
	`"label":{"type":"string","minLength":1,"maxLength":80},` +
	`"url":{"type":"string","maxLength":2000}},"required":["label","url"],"additionalProperties":false},` +
	`"stack":{"type":"object","description":"Nodes from top to bottom.","properties":{` +
	`"children":{"$ref":"#/$defs/children"}},"required":["children"],"additionalProperties":false},` +
	`"h_stack":{"type":"object","description":"Nodes from left to right, such as tiles side by side.","properties":{` +
	`"children":{"$ref":"#/$defs/children"},` +
	`"divided":{"type":"boolean","description":"A thin separator between two."}},` +
	`"required":["children"],"additionalProperties":false}},` +
	`"additionalProperties":false},` +
	`"children":{"type":"array","minItems":1,"items":{"$ref":"#/$defs/node"}},` +
	`"status":{"type":"string","enum":` + names(statuses) + `,"description":"A state, drawn as an icon."},` +
	`"tone":{"type":"string","enum":` + names(tones) + `,"description":"The color of the value, which its text ` +
	`must also tell."},` +
	`"diff":{"type":"object","description":"Added and removed lines.","properties":{` +
	`"added":{"type":"integer","minimum":0},"removed":{"type":"integer","minimum":0}},"additionalProperties":false}}}`)

// names is the JSON array of the keys of m, sorted.
func names[V any](m map[string]V) string {
	return list(slices.Sorted(maps.Keys(m)))
}

// list is the JSON array of values.
func list(values []string) string {
	quoted := make([]string, len(values))
	for i, v := range values {
		quoted[i] = strconv.Quote(v)
	}
	return "[" + strings.Join(quoted, ",") + "]"
}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "show_view",
		Description: "Shows a card with a view you compose from the components the inspector draws: " +
			"sections, rows with a status and a value, progress bars, tiles, counts of changed lines and " +
			"links, stacked, side by side or folded. Use it for live state no other card fits, such as " +
			"the progress of a migration, and show it again with the same key to update it in place as " +
			"the work goes. The buttons of actions send you a message when clicked.",
		InputSchema: inputSchema,
	}
}

func (kind) Build(_ context.Context, _ card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	key, err := parseKey(in.Key)
	if err != nil {
		return card.Draft{}, err
	}
	if len(in.View) == 0 {
		return card.Draft{}, card.Invalid("the view needs at least one block")
	}
	b := &builder{}
	blocks, err := b.nodes(in.View, 1, "block")
	if err != nil {
		return card.Draft{}, err
	}
	actions, err := buildActions(in.Actions)
	if err != nil {
		return card.Draft{}, err
	}
	return card.Draft{
		Key:      key,
		Title:    title,
		Fallback: strings.Join(b.lines, "\n"),
		Symbol:   "rectangle.3.group",
		Body:     card.Body{View: &hubloov1.ViewCard{View: catalogue.Stack(blocks...)}},
		Actions:  actions,
	}, nil
}

// parseKey returns the key named by s, trimmed, empty for none.
func parseKey(s string) (string, error) {
	key := strings.TrimSpace(s)
	switch {
	case key == "":
		return "", nil
	case len(key) > MaxKeyLength:
		return "", card.Invalid("the key has more than %d characters", MaxKeyLength)
	case !keyPattern.MatchString(key):
		return "", card.Invalid("the key %q holds a character other than a letter, a digit, -, _ and .", key)
	}
	return key, nil
}

// builder makes the nodes of the view from those of the input, counting them, and writes the lines
// of the fallback text as it goes.
type builder struct {
	count int
	lines []string
}

// nodes makes the nodes of in, which stand at depth, the blocks of the view at 1; each is named
// in the errors as what, followed by its place.
func (b *builder) nodes(in []node, depth int, what string) ([]*hubloov1.View, error) {
	if depth > MaxDepth {
		return nil, card.Invalid("the view nests more than %d levels", MaxDepth)
	}
	out := make([]*hubloov1.View, 0, len(in))
	for i, n := range in {
		b.count++
		if b.count > MaxNodes {
			return nil, card.Invalid("the view holds more than %d components", MaxNodes)
		}
		built, err := b.node(n, depth)
		if err != nil {
			return nil, fmt.Errorf("%s %d: %w", what, i+1, err)
		}
		out = append(out, built)
	}
	return out, nil
}

// children makes the children of a container at depth, refusing none.
func (b *builder) children(in []node, depth int, container string) ([]*hubloov1.View, error) {
	if len(in) == 0 {
		return nil, card.Invalid("the %s has no children", container)
	}
	return b.nodes(in, depth+1, "child")
}

// node makes the one component n sets.
func (b *builder) node(n node, depth int) (*hubloov1.View, error) {
	if set := n.components(); set != 1 {
		return nil, card.Invalid("a node sets %d components, not one: put each in a node of its own", set)
	}
	switch {
	case n.Section != nil:
		return b.section(n.Section, depth)
	case n.Row != nil:
		return b.row(n.Row)
	case n.ProgressRow != nil:
		return b.progressRow(n.ProgressRow)
	case n.CollapsibleList != nil:
		children, err := b.children(n.CollapsibleList.Children, depth, "collapsible list")
		if err != nil {
			return nil, err
		}
		return collapsible(n.CollapsibleList, children)
	case n.StatusIcon != nil:
		return b.statusIcon(n.StatusIcon)
	case n.DiffStats != nil:
		return b.diffStats(n.DiffStats)
	case n.Tile != nil:
		return b.tile(n.Tile)
	case n.ExternalLink != nil:
		return b.externalLink(n.ExternalLink)
	case n.Stack != nil:
		children, err := b.children(n.Stack.Children, depth, "stack")
		if err != nil {
			return nil, err
		}
		return catalogue.Stack(children...), nil
	default:
		children, err := b.children(n.HStack.Children, depth, "h_stack")
		if err != nil {
			return nil, err
		}
		return catalogue.HStack(n.HStack.Divided, children...), nil
	}
}

// components counts the components n sets.
func (n node) components() int {
	set := 0
	for _, isSet := range []bool{
		n.Section != nil, n.Row != nil, n.ProgressRow != nil, n.CollapsibleList != nil, n.StatusIcon != nil,
		n.DiffStats != nil, n.Tile != nil, n.ExternalLink != nil, n.Stack != nil, n.HStack != nil,
	} {
		if isSet {
			set++
		}
	}
	return set
}

func (b *builder) section(s *section, depth int) (*hubloov1.View, error) {
	title, err := optional("section title", s.Title, MaxTitleLength)
	if err != nil {
		return nil, err
	}
	trailing, err := optional("trailing text", s.TrailingText, MaxValueLength)
	if err != nil {
		return nil, err
	}
	link, err := webLink(s.Link)
	if err != nil {
		return nil, err
	}
	b.line(joined(": ", title, trailing))
	children, err := b.children(s.Children, depth, "section")
	if err != nil {
		return nil, err
	}
	return catalogue.LinkedSection(title, trailing, link, children...), nil
}

func (b *builder) row(r *row) (*hubloov1.View, error) {
	rowText, err := optional("text", r.Text, MaxTextLength)
	if err != nil {
		return nil, err
	}
	code, err := optional("code", r.Code, MaxValueLength)
	if err != nil {
		return nil, err
	}
	if rowText == "" && code == "" {
		return nil, card.Invalid("the row needs a text or a code")
	}
	if r.Symbol != "" && r.Status != "" {
		return nil, card.Invalid("a row takes a symbol or a status, not both")
	}
	if r.Symbol != "" && !slices.Contains(symbols, r.Symbol) {
		return nil, card.Invalid("the symbol %q is not one a row draws: use one of the symbols of the schema", r.Symbol)
	}
	status, err := parseStatus(r.Status, false)
	if err != nil {
		return nil, err
	}
	value, err := optional("trailing value", r.TrailingValue, MaxValueLength)
	if err != nil {
		return nil, err
	}
	tone, err := parseTone(r.TrailingTone)
	if err != nil {
		return nil, err
	}
	diff, err := buildDiff(r.TrailingDiff)
	if err != nil {
		return nil, err
	}
	link, err := webLink(r.Link)
	if err != nil {
		return nil, err
	}
	b.line(joined(" ", joined(" · ", joined(" ", code, rowText), value), diffText(diff), parenthesized(statusWords[status])))
	return catalogue.Row(&hubloov1.Row{
		Symbol: r.Symbol, Status: status, Code: code, Text: rowText, Mono: r.Mono, Muted: r.Muted,
		TrailingValue: value, TrailingTone: tone, TrailingDiff: diff, Link: link,
	}), nil
}

func (b *builder) progressRow(p *progressRow) (*hubloov1.View, error) {
	label, err := card.Required("label", p.Label, MaxLabelLength)
	if err != nil {
		return nil, err
	}
	if p.Fraction == nil {
		return nil, card.Invalid("the progress row needs a fraction from 0 to 1")
	}
	fraction, err := parseFraction(*p.Fraction)
	if err != nil {
		return nil, err
	}
	value, err := optional("value text", p.ValueText, MaxValueLength)
	if err != nil {
		return nil, err
	}
	tone, err := parseTone(p.Tone)
	if err != nil {
		return nil, err
	}
	shown := value
	if shown == "" {
		shown = strconv.Itoa(int(math.Round(fraction*100))) + "%"
	}
	b.line(label + ": " + shown)
	return catalogue.ProgressRow(&hubloov1.ProgressRow{Label: label, Fraction: fraction, ValueText: value, Tone: tone}), nil
}

// collapsible makes the list of l, whose children are built.
func collapsible(l *collapsibleList, children []*hubloov1.View) (*hubloov1.View, error) {
	more, err := optional("more label", l.MoreLabel, MaxMoreLabelLength)
	if err != nil {
		return nil, err
	}
	visible := l.VisibleCount
	switch {
	case visible < 0:
		return nil, card.Invalid("the visible count is %d, not 1 or more", visible)
	case visible == 0:
		visible = DefaultVisibleCount
	}
	return catalogue.CollapsibleList(visible, more, children...), nil
}

func (b *builder) statusIcon(s *statusIcon) (*hubloov1.View, error) {
	status, err := parseStatus(s.Status, true)
	if err != nil {
		return nil, err
	}
	b.line(statusWords[status])
	return catalogue.StatusIcon(status), nil
}

func (b *builder) diffStats(d *diffStats) (*hubloov1.View, error) {
	diff, err := buildDiff(d)
	if err != nil {
		return nil, err
	}
	if diff == nil {
		return nil, card.Invalid("the diff stats count no line")
	}
	b.line(diffText(diff))
	return catalogue.DiffStats(diff.GetAdded(), diff.GetRemoved()), nil
}

func (b *builder) tile(t *tile) (*hubloov1.View, error) {
	label, err := card.Required("label", t.Label, MaxLabelLength)
	if err != nil {
		return nil, err
	}
	value, err := card.Required("value", t.Value, MaxValueLength)
	if err != nil {
		return nil, err
	}
	unit, err := optional("unit", t.Unit, MaxUnitLength)
	if err != nil {
		return nil, err
	}
	built := &hubloov1.Tile{Label: label, Value: value, Unit: unit}
	if t.Fraction != nil {
		fraction, err := parseFraction(*t.Fraction)
		if err != nil {
			return nil, err
		}
		built.Fraction = &fraction
	}
	b.line(label + ": " + joined(" ", value, unit))
	return catalogue.Tile(built), nil
}

func (b *builder) externalLink(l *externalLink) (*hubloov1.View, error) {
	link, err := card.Link(l.Label, l.URL)
	if err != nil {
		return nil, err
	}
	b.line(link.GetLabel() + ": " + link.GetUrl())
	return catalogue.ExternalLink(link.GetUrl(), link.GetLabel()), nil
}

// line adds s to the fallback text, unless it is empty.
func (b *builder) line(s string) {
	if s != "" {
		b.lines = append(b.lines, s)
	}
}

// buildActions checks the buttons of the input and makes the actions of the card.
func buildActions(in []action) ([]*hubloov1.CardAction, error) {
	if len(in) > MaxActions {
		return nil, card.Invalid("a view card holds at most %d buttons, not %d", MaxActions, len(in))
	}
	actions := make([]*hubloov1.CardAction, 0, len(in))
	seen := make(map[string]bool, len(in))
	primaries := 0
	for i, a := range in {
		built, err := buildAction(a)
		if err != nil {
			return nil, fmt.Errorf("action %d: %w", i+1, err)
		}
		if seen[built.GetActionId()] {
			return nil, card.Invalid("two buttons have the id %q", built.GetActionId())
		}
		seen[built.GetActionId()] = true
		if built.GetStyle() == hubloov1.ActionButtonStyle_ACTION_BUTTON_STYLE_PRIMARY {
			primaries++
		}
		actions = append(actions, built)
	}
	if primaries > 1 {
		return nil, card.Invalid("a view card has one primary button at most, not %d", primaries)
	}
	return actions, nil
}

// buildAction checks a button of the input and makes its action.
func buildAction(a action) (*hubloov1.CardAction, error) {
	if !actionIDPattern.MatchString(a.ID) {
		return nil, card.Invalid("the id %q is not 1 to 40 lowercase letters, digits, - and _, starting with a letter or a digit", a.ID)
	}
	label, err := card.Required("label", a.Label, MaxActionLabelLength)
	if err != nil {
		return nil, err
	}
	confirm, err := optional("confirm", a.Confirm, MaxConfirmLength)
	if err != nil {
		return nil, err
	}
	style := hubloov1.ActionButtonStyle_ACTION_BUTTON_STYLE_UNSPECIFIED
	if a.Style != "" {
		named, ok := styles[a.Style]
		if !ok {
			return nil, card.Invalid("the style %q is none of primary, secondary and destructive", a.Style)
		}
		style = named
	}
	return &hubloov1.CardAction{ActionId: a.ID, Label: label, Style: style, Confirm: confirm}, nil
}

// optional returns value trimmed, empty for none, and refuses it longer than maxLength characters.
func optional(field, value string, maxLength int) (string, error) {
	trimmed := strings.TrimSpace(value)
	if !text.Fits(trimmed, maxLength) {
		return "", card.Invalid("the %s has more than %d characters", field, maxLength)
	}
	return trimmed, nil
}

// webLink returns the address of a link without a label of its own, as that of a section or a
// row, empty for none; card.Link checks it.
func webLink(address string) (string, error) {
	if address == "" {
		return "", nil
	}
	link, err := card.Link("link", address)
	if err != nil {
		return "", err
	}
	return link.GetUrl(), nil
}

// parseStatus returns the state named by s; an empty one is unspecified, unless required.
func parseStatus(s string, required bool) (hubloov1.StatusKind, error) {
	if s == "" && !required {
		return hubloov1.StatusKind_STATUS_KIND_UNSPECIFIED, nil
	}
	status, ok := statuses[s]
	if !ok {
		return 0, card.Invalid("the status %q is not one of the schema", s)
	}
	return status, nil
}

// parseTone returns the tone named by s, unspecified for an empty one.
func parseTone(s string) (hubloov1.Tone, error) {
	if s == "" {
		return hubloov1.Tone_TONE_UNSPECIFIED, nil
	}
	tone, ok := tones[s]
	if !ok {
		return 0, card.Invalid("the tone %q is none of accent, danger, merged, secondary, success and warning", s)
	}
	return tone, nil
}

// parseFraction refuses a fraction out of 0 to 1.
func parseFraction(f float64) (float64, error) {
	if f < 0 || f > 1 {
		return 0, card.Invalid("the fraction %v is not from 0 to 1", f)
	}
	return f, nil
}

// buildDiff checks the counts of d, nil for none or for no line.
func buildDiff(d *diffStats) (*hubloov1.DiffStats, error) {
	switch {
	case d == nil:
		return nil, nil
	case d.Added < 0 || d.Removed < 0 || d.Added > MaxLineCount || d.Removed > MaxLineCount:
		return nil, card.Invalid("a count of lines is from 0 to %d", MaxLineCount)
	case d.Added == 0 && d.Removed == 0:
		return nil, nil
	}
	return &hubloov1.DiffStats{Added: int32(d.Added), Removed: int32(d.Removed)}, nil //nolint:gosec // bounded above
}

// diffText writes the counts of d as the fallback text reads them, empty for none.
func diffText(d *hubloov1.DiffStats) string {
	var parts []string
	if d.GetAdded() > 0 {
		parts = append(parts, "+"+strconv.Itoa(int(d.GetAdded())))
	}
	if d.GetRemoved() > 0 {
		parts = append(parts, "−"+strconv.Itoa(int(d.GetRemoved())))
	}
	return strings.Join(parts, " ")
}

// joined joins the parts that are not empty with sep.
func joined(sep string, parts ...string) string {
	return strings.Join(slices.DeleteFunc(parts, func(s string) bool { return s == "" }), sep)
}

// parenthesized is s between parentheses, empty for an empty s.
func parenthesized(s string) string {
	if s == "" {
		return ""
	}
	return "(" + s + ")"
}
