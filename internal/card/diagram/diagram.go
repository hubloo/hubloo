// Package diagram is the card of the tool show_diagram: a diagram the agent writes in Mermaid. The
// service parses the subset of Mermaid the app draws natively, a flowchart or a sequence diagram,
// and refuses the rest in words the agent reads; the card holds the graph, which the app lays out
// and draws with the rows of the conversation, never a script nor an image.
package diagram

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool show_diagram in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-diagram", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the diagram holds.
	MaxTitleLength = 120
	// MaxSourceLength is the most characters the Mermaid of the diagram holds.
	MaxSourceLength = 8000
	// MaxLabelLength is the most characters a label holds: of a node, an edge, a participant, a
	// message or a note.
	MaxLabelLength = 160
	// MaxNodes is the most nodes a flowchart holds.
	MaxNodes = 40
	// MaxEdges is the most edges a flowchart holds.
	MaxEdges = 60
	// MaxParticipants is the most participants a sequence diagram holds.
	MaxParticipants = 8
	// MaxSteps is the most messages and notes a sequence diagram holds.
	MaxSteps = 50
	// MaxHighlights is the most nodes or participants the agent highlights.
	MaxHighlights = 8
)

// New returns the tool show_diagram, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives show_diagram.
type input struct {
	Title     string   `json:"title"`
	Mermaid   string   `json:"mermaid"`
	Highlight []string `json:"highlight"`
}

// kind is the Kind of the cards of show_diagram.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "show_diagram",
		Description: "Shows a card with a diagram you write in Mermaid, which the app draws natively: a " +
			"flowchart of how parts connect or a process branches, or a sequence diagram of who calls " +
			"whom, in which order. Use it to explain an architecture, a flow or an exchange the user " +
			"should see at a glance, rather than describing it in prose. The app draws a subset of " +
			"Mermaid. flowchart (or graph) with TB, TD, BT, LR or RL; nodes A[text], A(text), A([text]), " +
			"A[(text)], A((text)), A{text}, A{{text}}; edges -->, ---, -.->, ==>, <--> and --x, labelled " +
			"A -- text --> B or A -->|text| B; chains A --> B --> C and A & B --> C. sequenceDiagram with " +
			"participant and actor (X as Name); messages ->>, -->>, ->, -->, -x, --x, -), --); notes " +
			"left of, right of and over A,B. Not drawn, and refused: subgraph, click, the blocks loop, " +
			"alt, opt, par, critical, break, rect and box, and other diagram types. style, classDef, " +
			"class and linkStyle are ignored: the app owns the colors. Write a line break in a label " +
			"as <br>. Keep it small: at most 40 nodes and 60 edges, or 8 participants and 50 steps.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the diagram shows, a few words.","minLength":1,"maxLength":120},` +
			`"mermaid":{"type":"string","description":"The diagram, in the subset of Mermaid the description lists, ` +
			`starting with flowchart, graph or sequenceDiagram.","minLength":1,"maxLength":8000},` +
			`"highlight":{"type":"array","description":"The ids of the nodes or participants to point the user at, ` +
			`such as the part you change.","maxItems":8,"items":{"type":"string","minLength":1}}},` +
			`"required":["title","mermaid"],"additionalProperties":false}`),
	}
}

func (kind) Build(_ context.Context, _ card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	source, err := card.Required("mermaid", in.Mermaid, MaxSourceLength)
	if err != nil {
		return card.Draft{}, err
	}
	if len(in.Highlight) > MaxHighlights {
		return card.Draft{}, card.Invalid("a diagram highlights at most %d ids, not %d", MaxHighlights, len(in.Highlight))
	}
	header, body := split(source)
	if header.text == "" {
		return card.Draft{}, card.Invalid("the mermaid holds no diagram")
	}
	d := &hubloov1.DiagramCard{Source: source}
	var lines []string
	switch keyword := strings.Fields(header.text)[0]; keyword {
	case "flowchart", "graph":
		chart, err := parseFlowchart(header, body, in.Highlight)
		if err != nil {
			return card.Draft{}, err
		}
		d.Diagram = &hubloov1.DiagramCard_Flowchart{Flowchart: chart}
		lines = flowchartLines(chart)
	case "sequenceDiagram":
		sequence, err := parseSequence(header, body, in.Highlight)
		if err != nil {
			return card.Draft{}, err
		}
		d.Diagram = &hubloov1.DiagramCard_Sequence{Sequence: sequence}
		lines = sequenceLines(sequence)
	default:
		return card.Draft{}, card.Invalid(
			"line %d: the diagram starts with flowchart, graph or sequenceDiagram, not %q: the app draws no other type",
			header.line, text.Head(keyword, 40))
	}
	return card.Draft{
		Title:    title,
		Fallback: strings.Join(lines, "\n"),
		Symbol:   "point.3.connected.trianglepath.dotted",
		Body:     card.Body{Diagram: d},
	}, nil
}

// highlights returns the ids of the input as a set, so that a parser marks what it finds and the
// ids it never found are told to the agent.
func highlights(ids []string) map[string]bool {
	set := make(map[string]bool, len(ids))
	for _, id := range ids {
		set[strings.TrimSpace(id)] = false
	}
	return set
}

// unknownHighlight returns the error naming the first id of set that was never found, nil when all
// were.
func unknownHighlight(set map[string]bool, ids []string) error {
	for _, id := range ids {
		if !set[strings.TrimSpace(id)] {
			return card.Invalid("highlight names %q, which no node or participant of the diagram has as its id",
				text.Head(id, 40))
		}
	}
	return nil
}

// flowchartLines is the fallback text of a flowchart: an edge a line, then the nodes no edge
// reaches, a line each.
func flowchartLines(chart *hubloov1.DiagramFlowchart) []string {
	nodes := chart.GetNodes()
	linked := make([]bool, len(nodes))
	lines := make([]string, 0, len(chart.GetEdges())+len(nodes))
	for _, e := range chart.GetEdges() {
		linked[e.GetFrom()], linked[e.GetTo()] = true, true
		lines = append(lines, line(nodes[e.GetFrom()].GetLabel(), nodes[e.GetTo()].GetLabel(), e.GetArrow(), e.GetLabel()))
	}
	for i, n := range nodes {
		if !linked[i] {
			lines = append(lines, oneLine(n.GetLabel()))
		}
	}
	return lines
}

// sequenceLines is the fallback text of a sequence diagram: a step a line, a note with the names
// of its participants in brackets.
func sequenceLines(sequence *hubloov1.DiagramSequence) []string {
	participants := sequence.GetParticipants()
	lines := make([]string, 0, len(sequence.GetSteps()))
	for _, step := range sequence.GetSteps() {
		if m := step.GetMessage(); m != nil {
			from, to := participants[m.GetFrom()].GetLabel(), participants[m.GetTo()].GetLabel()
			lines = append(lines, line(from, to, m.GetArrow(), m.GetText()))
			continue
		}
		n := step.GetNote()
		names := oneLine(participants[n.GetFrom()].GetLabel())
		if n.GetTo() != n.GetFrom() {
			names += ", " + oneLine(participants[n.GetTo()].GetLabel())
		}
		lines = append(lines, "["+names+"] "+oneLine(n.GetText()))
	}
	if len(lines) == 0 {
		for _, p := range participants {
			lines = append(lines, oneLine(p.GetLabel()))
		}
	}
	return lines
}

// line writes a line of a diagram in plain text: its ends, the arrow between them, and its label.
func line(from, to string, arrow hubloov1.DiagramArrow, label string) string {
	glyph := "→"
	switch arrow {
	case hubloov1.DiagramArrow_DIAGRAM_ARROW_NONE:
		glyph = "—"
	case hubloov1.DiagramArrow_DIAGRAM_ARROW_BOTH:
		glyph = "↔"
	case hubloov1.DiagramArrow_DIAGRAM_ARROW_CROSS:
		glyph = "⇸"
	case hubloov1.DiagramArrow_DIAGRAM_ARROW_UNSPECIFIED, hubloov1.DiagramArrow_DIAGRAM_ARROW_END:
	}
	out := fmt.Sprintf("%s %s %s", oneLine(from), glyph, oneLine(to))
	if label != "" {
		out += ": " + oneLine(label)
	}
	return out
}

// oneLine is a label on one line, its line breaks turned into spaces.
func oneLine(label string) string {
	return strings.ReplaceAll(label, "\n", " ")
}
