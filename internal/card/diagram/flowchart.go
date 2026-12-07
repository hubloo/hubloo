package diagram

import (
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// directions are the directions a flowchart names after its keyword, by the direction they stand
// for.
var directions = map[string]hubloov1.DiagramDirection{
	"TB": hubloov1.DiagramDirection_DIAGRAM_DIRECTION_TOP_BOTTOM,
	"TD": hubloov1.DiagramDirection_DIAGRAM_DIRECTION_TOP_BOTTOM,
	"BT": hubloov1.DiagramDirection_DIAGRAM_DIRECTION_BOTTOM_TOP,
	"LR": hubloov1.DiagramDirection_DIAGRAM_DIRECTION_LEFT_RIGHT,
	"RL": hubloov1.DiagramDirection_DIAGRAM_DIRECTION_RIGHT_LEFT,
}

// shape is how Mermaid writes the outline of a node: the brackets around its label.
type shape struct {
	open   string
	closes []string
	shape  hubloov1.DiagramShape
}

// shapes are the outlines of nodes, the longest opening first so that ([ is not read as (. The
// rarer ones, a subroutine, a parallelogram, a trapezoid or a flag, are drawn as rectangles.
var shapes = []shape{
	{"(((", []string{")))"}, hubloov1.DiagramShape_DIAGRAM_SHAPE_CIRCLE},
	{"([", []string{"])"}, hubloov1.DiagramShape_DIAGRAM_SHAPE_STADIUM},
	{"[(", []string{")]"}, hubloov1.DiagramShape_DIAGRAM_SHAPE_CYLINDER},
	{"[[", []string{"]]"}, hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE},
	{"((", []string{"))"}, hubloov1.DiagramShape_DIAGRAM_SHAPE_CIRCLE},
	{"{{", []string{"}}"}, hubloov1.DiagramShape_DIAGRAM_SHAPE_HEXAGON},
	{"[/", []string{"/]", `\]`}, hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE},
	{`[\`, []string{`\]`, "/]"}, hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE},
	{"[", []string{"]"}, hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE},
	{"(", []string{")"}, hubloov1.DiagramShape_DIAGRAM_SHAPE_ROUNDED},
	{"{", []string{"}"}, hubloov1.DiagramShape_DIAGRAM_SHAPE_DIAMOND},
	{">", []string{"]"}, hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE},
}

// flowchart parses the statements of a flowchart into its nodes and edges.
type flowchart struct {
	chart *hubloov1.DiagramFlowchart
	// ids are the indexes of the nodes, by their id.
	ids map[string]uint32
	// marked are the ids to highlight, true once a node has the id.
	marked map[string]bool
}

// parseFlowchart parses the flowchart whose header is header and whose statements are body, and
// highlights the nodes whose ids highlight names.
func parseFlowchart(header statement, body []statement, highlight []string) (*hubloov1.DiagramFlowchart, error) {
	fields := strings.Fields(header.text)
	direction := hubloov1.DiagramDirection_DIAGRAM_DIRECTION_TOP_BOTTOM
	switch {
	case len(fields) == 2:
		d, ok := directions[fields[1]]
		if !ok {
			return nil, card.Invalid("line %d: the direction %q is none of TB, TD, BT, LR and RL", header.line, excerpt(fields[1]))
		}
		direction = d
	case len(fields) > 2:
		return nil, card.Invalid("line %d: the header is %s and a direction, not %q", header.line, fields[0], excerpt(header.text))
	}
	f := &flowchart{
		chart:  &hubloov1.DiagramFlowchart{Direction: direction},
		ids:    map[string]uint32{},
		marked: highlights(highlight),
	}
	for _, s := range body {
		for _, part := range parts(s) {
			if err := f.statement(part); err != nil {
				return nil, err
			}
		}
	}
	switch {
	case len(f.chart.GetNodes()) == 0:
		return nil, card.Invalid("the flowchart has no node")
	case len(f.chart.GetNodes()) > MaxNodes:
		return nil, card.Invalid("a flowchart holds at most %d nodes, not %d", MaxNodes, len(f.chart.GetNodes()))
	case len(f.chart.GetEdges()) > MaxEdges:
		return nil, card.Invalid("a flowchart holds at most %d edges, not %d", MaxEdges, len(f.chart.GetEdges()))
	}
	if err := unknownHighlight(f.marked, highlight); err != nil {
		return nil, err
	}
	return f.chart, nil
}

// parts splits a statement at its semicolons, those outside a label, which Mermaid reads as the end
// of a statement.
func parts(s statement) []statement {
	var out []statement
	depth, quoted, piped, start := 0, false, false, 0
	for i, r := range s.text {
		switch {
		case r == '"':
			quoted = !quoted
		case quoted:
		case r == '|':
			piped = !piped
		case piped:
		case strings.ContainsRune("([{", r):
			depth++
		case strings.ContainsRune(")]}", r) && depth > 0:
			depth--
		case r == ';' && depth == 0:
			out = append(out, statement{line: s.line, text: s.text[start:i]})
			start = i + 1
		}
	}
	out = append(out, statement{line: s.line, text: s.text[start:]})
	kept := out[:0]
	for _, p := range out {
		if p.text = strings.TrimSpace(p.text); p.text != "" {
			kept = append(kept, p)
		}
	}
	return kept
}

// statement reads one statement of the flowchart: a style or a title for accessibility, which it
// ignores, or a chain of nodes and edges.
func (f *flowchart) statement(s statement) error {
	switch keyword := strings.TrimSuffix(strings.Fields(s.text)[0], ":"); keyword {
	case "style", "classDef", "class", "linkStyle", "accTitle", "accDescr":
		return nil
	case "subgraph", "end", "direction":
		return card.Invalid("line %d: subgraphs are not drawn: write the nodes and edges without subgraph and end", s.line)
	case "click":
		return card.Invalid("line %d: click is not supported: a diagram card opens nothing", s.line)
	}
	sc := &scanner{s: s.text, line: s.line}
	from, err := f.group(sc)
	if err != nil {
		return err
	}
	for {
		sc.spaces()
		if sc.done() {
			return nil
		}
		e, err := sc.edge()
		if err != nil {
			return err
		}
		sc.spaces()
		to, err := f.group(sc)
		if err != nil {
			return err
		}
		for _, a := range from {
			for _, b := range to {
				f.chart.Edges = append(f.chart.Edges, &hubloov1.DiagramEdge{
					From: a, To: b, Label: e.label, Line: e.line, Arrow: e.arrow,
				})
			}
		}
		from = to
	}
}

// group reads the nodes of a statement joined by &, and returns their indexes.
func (f *flowchart) group(sc *scanner) ([]uint32, error) {
	var group []uint32
	for {
		sc.spaces()
		index, err := f.node(sc)
		if err != nil {
			return nil, err
		}
		group = append(group, index)
		sc.spaces()
		if !sc.eat("&") {
			return group, nil
		}
	}
}

// node reads a node: its id, then its outline and label when the statement gives them. A node
// named again with an outline takes it, as in Mermaid; one named without takes its id as its label.
func (f *flowchart) node(sc *scanner) (uint32, error) {
	id := sc.id()
	if id == "" {
		return 0, sc.fail("expected the id of a node")
	}
	if sc.has("@{") {
		return 0, sc.fail("the shapes written A@{ … } are not supported: write A[text], A(text), A{text} or another")
	}
	outline, text, defined, err := sc.outline()
	if err != nil {
		return 0, err
	}
	if sc.eat(":::") {
		sc.id()
	}
	index, known := f.ids[id]
	if !known {
		index = uint32(len(f.chart.Nodes)) //nolint:gosec // MaxNodes keeps the count small.
		f.ids[id] = index
		f.chart.Nodes = append(f.chart.Nodes, &hubloov1.DiagramNode{
			Label: id, Shape: hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE,
		})
		if _, wanted := f.marked[id]; wanted {
			f.marked[id] = true
			f.chart.Nodes[index].Highlighted = true
		}
	}
	if defined {
		n := f.chart.Nodes[index]
		n.Shape = outline
		if text != "" {
			n.Label = text
		}
	}
	return index, nil
}

// edge is what a link between two nodes says: its label, its line and its arrowheads.
type edge struct {
	label string
	line  hubloov1.DiagramLine
	arrow hubloov1.DiagramArrow
}

// scanner reads a statement of a flowchart from left to right.
type scanner struct {
	s    string
	pos  int
	line int
}

func (sc *scanner) done() bool { return sc.pos >= len(sc.s) }

func (sc *scanner) rest() string { return sc.s[sc.pos:] }

func (sc *scanner) has(prefix string) bool { return strings.HasPrefix(sc.rest(), prefix) }

// eat moves past prefix when the statement goes on with it, and tells whether it did.
func (sc *scanner) eat(prefix string) bool {
	if !sc.has(prefix) {
		return false
	}
	sc.pos += len(prefix)
	return true
}

func (sc *scanner) spaces() {
	for !sc.done() && (sc.s[sc.pos] == ' ' || sc.s[sc.pos] == '\t') {
		sc.pos++
	}
}

// count moves past the run of c and returns its length.
func (sc *scanner) count(c byte) int {
	n := 0
	for !sc.done() && sc.s[sc.pos] == c {
		sc.pos++
		n++
	}
	return n
}

// fail is the error of the statement at the position of the scanner.
func (sc *scanner) fail(reason string) error {
	if sc.done() {
		return card.Invalid("line %d: %s, at the end of %q", sc.line, reason, excerpt(sc.s))
	}
	return card.Invalid("line %d: %s, at %q", sc.line, reason, excerpt(sc.rest()))
}

// id reads the id of a node: letters, digits and underscores, and dashes between them, as long as
// two do not follow each other, where an edge starts.
func (sc *scanner) id() string {
	start := sc.pos
	for !sc.done() {
		r, size := utf8.DecodeRuneInString(sc.rest())
		switch {
		case unicode.IsLetter(r) || unicode.IsDigit(r) || r == '_':
		case r == '-' && sc.pos > start && sc.pos+1 < len(sc.s) && isIDByte(sc.s[sc.pos+1]):
		default:
			return sc.s[start:sc.pos]
		}
		sc.pos += size
	}
	return sc.s[start:sc.pos]
}

// isIDByte tells whether b starts a letter, a digit or an underscore of an id: a byte past ASCII
// starts a letter of another script.
func isIDByte(b byte) bool {
	return b >= 0x80 || b == '_' || (b >= '0' && b <= '9') || (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z')
}

// outline reads the brackets of a node and its label inside them; defined is false when the node
// has none.
func (sc *scanner) outline() (outline hubloov1.DiagramShape, text string, defined bool, err error) {
	for _, sh := range shapes {
		if !sc.has(sh.open) {
			continue
		}
		sc.pos += len(sh.open)
		raw, err := sc.until(sh.closes)
		if err != nil {
			return 0, "", false, err
		}
		text, err := label(statement{line: sc.line}, raw)
		if err != nil {
			return 0, "", false, err
		}
		return sh.shape, text, true, nil
	}
	return 0, "", false, nil
}

// until reads up to the first of closes, past a label in quotes, and moves past it.
func (sc *scanner) until(closes []string) (string, error) {
	start := sc.pos
	sc.spaces()
	if sc.has(`"`) {
		end := strings.IndexByte(sc.s[sc.pos+1:], '"')
		if end < 0 {
			return "", sc.fail("a label in quotes is not closed")
		}
		sc.pos += end + 2
		sc.spaces()
	}
	for !sc.done() {
		for _, c := range closes {
			if sc.has(c) {
				raw := sc.s[start:sc.pos]
				sc.pos += len(c)
				return raw, nil
			}
		}
		sc.pos++
	}
	return "", card.Invalid("line %d: the label of a node is not closed with %s, in %q", sc.line, closes[0], excerpt(sc.s))
}

// edge reads the link between two nodes: -->, ---, -.->, ==>, <--> or --x, with its label written
// inside it (-- text -->) or after it (-->|text|).
func (sc *scanner) edge() (edge, error) {
	start := sc.pos
	back := sc.eat("<")
	e, ok, err := sc.link()
	if err != nil {
		return edge{}, err
	}
	if !ok {
		sc.pos = start
		if sc.has("~~~") {
			return edge{}, sc.fail("the invisible link ~~~ is not drawn")
		}
		return edge{}, sc.fail("expected an edge such as --> or the end of the statement")
	}
	switch {
	case back && e.arrow == hubloov1.DiagramArrow_DIAGRAM_ARROW_END:
		e.arrow = hubloov1.DiagramArrow_DIAGRAM_ARROW_BOTH
	case back && e.arrow == hubloov1.DiagramArrow_DIAGRAM_ARROW_NONE:
		sc.pos = start
		return edge{}, sc.fail("an edge that starts with < ends with >, as <-->")
	}
	sc.spaces()
	if sc.eat("|") {
		end := strings.IndexByte(sc.rest(), '|')
		if end < 0 {
			return edge{}, sc.fail("the label of an edge is not closed with |")
		}
		text, err := label(statement{line: sc.line}, sc.rest()[:end])
		if err != nil {
			return edge{}, err
		}
		sc.pos += end + 1
		e.label = text
	}
	return e, nil
}

// link reads the line and the head of an edge, and the label written inside it; ok is false when
// the statement does not go on with an edge.
func (sc *scanner) link() (e edge, ok bool, err error) {
	switch {
	case sc.has("-."):
		return sc.dotted()
	case sc.has("--"):
		return sc.lined('-', hubloov1.DiagramLine_DIAGRAM_LINE_SOLID)
	case sc.has("=="):
		return sc.lined('=', hubloov1.DiagramLine_DIAGRAM_LINE_THICK)
	}
	return edge{}, false, nil
}

// lined reads a solid or a thick edge, made of c: two at least and a head, three at least without,
// or two, a label and the closing edge.
func (sc *scanner) lined(c byte, line hubloov1.DiagramLine) (edge, bool, error) {
	n := sc.count(c)
	if arrow, ok := sc.head(); ok {
		return edge{line: line, arrow: arrow}, true, nil
	}
	if n >= 3 {
		return edge{line: line, arrow: hubloov1.DiagramArrow_DIAGRAM_ARROW_NONE}, true, nil
	}
	closing := strings.Repeat(string(c), 2)
	end := strings.Index(sc.rest(), closing)
	if end < 0 {
		return edge{}, false, sc.fail("an edge with a label inside it is not closed, as -- text -->")
	}
	text, err := label(statement{line: sc.line}, sc.rest()[:end])
	if err != nil {
		return edge{}, false, err
	}
	sc.pos += end
	closed := sc.count(c)
	arrow, ok := sc.head()
	if !ok && closed < 3 {
		return edge{}, false, sc.fail("an edge with a label inside it ends with a head or a third line, as -- text --> or -- text ---")
	}
	if !ok {
		arrow = hubloov1.DiagramArrow_DIAGRAM_ARROW_NONE
	}
	return edge{label: text, line: line, arrow: arrow}, true, nil
}

// dotted reads a dotted edge: -.-, -.-> or -. text .->.
func (sc *scanner) dotted() (edge, bool, error) {
	sc.pos++
	dots := sc.count('.')
	var text string
	if !sc.has("-") && dots == 1 {
		end := strings.Index(sc.rest(), ".-")
		if end < 0 {
			return edge{}, false, sc.fail("a dotted edge with a label inside it is not closed, as -. text .->")
		}
		t, err := label(statement{line: sc.line}, sc.rest()[:end])
		if err != nil {
			return edge{}, false, err
		}
		text = t
		sc.pos += end
		sc.count('.')
	}
	if sc.count('-') == 0 {
		return edge{}, false, sc.fail("a dotted edge ends with -, as -.- or -.->")
	}
	arrow, ok := sc.head()
	if !ok {
		arrow = hubloov1.DiagramArrow_DIAGRAM_ARROW_NONE
	}
	return edge{label: text, line: hubloov1.DiagramLine_DIAGRAM_LINE_DOTTED, arrow: arrow}, true, nil
}

// head reads the head of an edge: > an arrow, x a cross and o, a circle, drawn as an arrow. A letter
// x or o is a head only when no id goes on after it.
func (sc *scanner) head() (hubloov1.DiagramArrow, bool) {
	switch {
	case sc.eat(">"):
		return hubloov1.DiagramArrow_DIAGRAM_ARROW_END, true
	case (sc.has("x") || sc.has("o")) && (sc.pos+1 >= len(sc.s) || !isIDByte(sc.s[sc.pos+1])):
		cross := sc.has("x")
		sc.pos++
		if cross {
			return hubloov1.DiagramArrow_DIAGRAM_ARROW_CROSS, true
		}
		return hubloov1.DiagramArrow_DIAGRAM_ARROW_END, true
	}
	return 0, false
}
