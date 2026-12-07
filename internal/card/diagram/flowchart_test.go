package diagram

import (
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// chart builds the flowchart of mermaid, failing t when it is refused.
func chart(t *testing.T, mermaid string, highlight ...string) *hubloov1.DiagramFlowchart {
	t.Helper()
	d, err := build(t, mermaid, highlight...)
	require.NoError(t, err)
	require.NotNil(t, d.Body.Diagram.GetFlowchart())
	return d.Body.Diagram.GetFlowchart()
}

// edgeOf is an edge of a flowchart as a test reads it: the ids of its ends by their labels.
type edgeOf struct {
	from, to, label string
	line            hubloov1.DiagramLine
	arrow           hubloov1.DiagramArrow
}

// edgesOf returns the edges of c with the labels of their nodes.
func edgesOf(c *hubloov1.DiagramFlowchart) []edgeOf {
	out := make([]edgeOf, 0, len(c.GetEdges()))
	for _, e := range c.GetEdges() {
		out = append(out, edgeOf{
			from: c.GetNodes()[e.GetFrom()].GetLabel(), to: c.GetNodes()[e.GetTo()].GetLabel(),
			label: e.GetLabel(), line: e.GetLine(), arrow: e.GetArrow(),
		})
	}
	return out
}

const (
	solid  = hubloov1.DiagramLine_DIAGRAM_LINE_SOLID
	dotted = hubloov1.DiagramLine_DIAGRAM_LINE_DOTTED
	thick  = hubloov1.DiagramLine_DIAGRAM_LINE_THICK
	end    = hubloov1.DiagramArrow_DIAGRAM_ARROW_END
	none   = hubloov1.DiagramArrow_DIAGRAM_ARROW_NONE
	both   = hubloov1.DiagramArrow_DIAGRAM_ARROW_BOTH
	cross  = hubloov1.DiagramArrow_DIAGRAM_ARROW_CROSS
)

func TestTheDirectionOfAFlowchartIsStoredAsNamed(t *testing.T) {
	for header, want := range map[string]hubloov1.DiagramDirection{
		"graph":        hubloov1.DiagramDirection_DIAGRAM_DIRECTION_TOP_BOTTOM,
		"flowchart TB": hubloov1.DiagramDirection_DIAGRAM_DIRECTION_TOP_BOTTOM,
		"flowchart TD": hubloov1.DiagramDirection_DIAGRAM_DIRECTION_TOP_BOTTOM,
		"graph BT":     hubloov1.DiagramDirection_DIAGRAM_DIRECTION_BOTTOM_TOP,
		"graph LR":     hubloov1.DiagramDirection_DIAGRAM_DIRECTION_LEFT_RIGHT,
		"flowchart RL": hubloov1.DiagramDirection_DIAGRAM_DIRECTION_RIGHT_LEFT,
	} {
		t.Run(header, func(t *testing.T) {
			assert.Equal(t, want, chart(t, header+"\nA-->B").GetDirection())
		})
	}
}

func TestTheShapeOfANodeIsStoredAsWritten(t *testing.T) {
	for written, want := range map[string]hubloov1.DiagramShape{
		"A":            hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE,
		"A[text]":      hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE,
		"A(text)":      hubloov1.DiagramShape_DIAGRAM_SHAPE_ROUNDED,
		"A([text])":    hubloov1.DiagramShape_DIAGRAM_SHAPE_STADIUM,
		"A[(text)]":    hubloov1.DiagramShape_DIAGRAM_SHAPE_CYLINDER,
		"A((text))":    hubloov1.DiagramShape_DIAGRAM_SHAPE_CIRCLE,
		"A(((text)))":  hubloov1.DiagramShape_DIAGRAM_SHAPE_CIRCLE,
		"A{text}":      hubloov1.DiagramShape_DIAGRAM_SHAPE_DIAMOND,
		"A{{text}}":    hubloov1.DiagramShape_DIAGRAM_SHAPE_HEXAGON,
		"A[[text]]":    hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE,
		"A[/text/]":    hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE,
		`A[\text\]`:    hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE,
		`A[/text\]`:    hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE,
		"A>text]":      hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE,
		`A["(text)"]`:  hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE,
		"A[text]:::hl": hubloov1.DiagramShape_DIAGRAM_SHAPE_RECTANGLE,
	} {
		t.Run(written, func(t *testing.T) {
			c := chart(t, "graph TD\n"+written+" --> B")

			assert.Equal(t, want, c.GetNodes()[0].GetShape())
			assert.Len(t, c.GetNodes(), 2)
		})
	}
}

func TestTheLabelOfANodeIsItsTextOrItsID(t *testing.T) {
	c := chart(t, "graph TD\nA[\"Read (the) [file]\"] --> B\nC[] --> B\nD[One<br/>Two]")

	labels := make([]string, 0, len(c.GetNodes()))
	for _, n := range c.GetNodes() {
		labels = append(labels, n.GetLabel())
	}
	assert.Equal(t, []string{"Read (the) [file]", "B", "C", "One\nTwo"}, labels)
}

func TestANodeNamedAgainWithAnOutlineTakesIt(t *testing.T) {
	c := chart(t, "graph TD\nA --> B\nB{Ready?}\nB --> A")

	require.Len(t, c.GetNodes(), 2)
	assert.Equal(t, "Ready?", c.GetNodes()[1].GetLabel())
	assert.Equal(t, hubloov1.DiagramShape_DIAGRAM_SHAPE_DIAMOND, c.GetNodes()[1].GetShape())
}

func TestTheEdgesOfAFlowchartAreStoredAsWritten(t *testing.T) {
	for written, want := range map[string]edgeOf{
		"A-->B":               {"A", "B", "", solid, end},
		"A --> B":             {"A", "B", "", solid, end},
		"A ---> B":            {"A", "B", "", solid, end},
		"A --- B":             {"A", "B", "", solid, none},
		"A-.->B":              {"A", "B", "", dotted, end},
		"A -.- B":             {"A", "B", "", dotted, none},
		"A -..-> B":           {"A", "B", "", dotted, end},
		"A ==> B":             {"A", "B", "", thick, end},
		"A === B":             {"A", "B", "", thick, none},
		"A <--> B":            {"A", "B", "", solid, both},
		"A <-.-> B":           {"A", "B", "", dotted, both},
		"A <==> B":            {"A", "B", "", thick, both},
		"A --x B":             {"A", "B", "", solid, cross},
		"A --o B":             {"A", "B", "", solid, end},
		"A -- yes --> B":      {"A", "B", "yes", solid, end},
		"A-- two words ---B":  {"A", "B", "two words", solid, none},
		"A -- x --> B":        {"A", "B", "x", solid, end},
		"A --ok--> B":         {"A", "B", "ok", solid, end},
		"A -. maybe .-> B":    {"A", "B", "maybe", dotted, end},
		"A == sure ==> B":     {"A", "B", "sure", thick, end},
		"A == sure === B":     {"A", "B", "sure", thick, none},
		"A -->|yes| B":        {"A", "B", "yes", solid, end},
		"A-->|\"a;b\"|B":      {"A", "B", "a;b", solid, end},
		"A ---|plain| B":      {"A", "B", "plain", solid, none},
		"api-gateway --> db":  {"api-gateway", "db", "", solid, end},
		"Été --> Hiver":       {"Été", "Hiver", "", solid, end},
		"A --> xenon":         {"A", "xenon", "", solid, end},
		"A --> B:::important": {"A", "B", "", solid, end},
	} {
		t.Run(written, func(t *testing.T) {
			assert.Equal(t, []edgeOf{want}, edgesOf(chart(t, "graph TD\n"+written)))
		})
	}
}

func TestAChainLinksEachNodeToTheNext(t *testing.T) {
	c := chart(t, "graph LR\nA --> B -- then --> C ==> D")

	assert.Equal(t, []edgeOf{
		{"A", "B", "", solid, end},
		{"B", "C", "then", solid, end},
		{"C", "D", "", thick, end},
	}, edgesOf(c))
}

func TestAGroupLinksEachOfItsNodes(t *testing.T) {
	c := chart(t, "graph LR\nA & B --> C & D")

	assert.Equal(t, []edgeOf{
		{"A", "C", "", solid, end},
		{"A", "D", "", solid, end},
		{"B", "C", "", solid, end},
		{"B", "D", "", solid, end},
	}, edgesOf(c))
}

func TestStatementsSplitAtTheirSemicolons(t *testing.T) {
	c := chart(t, "graph TD\nA[\"a;b\"] --> B; B --> C(c;d);\n\n%% A --> Z\nC -->|e;f| A")

	assert.Equal(t, []edgeOf{
		{"a;b", "B", "", solid, end},
		{"B", "c;d", "", solid, end},
		{"c;d", "a;b", "e;f", solid, end},
	}, edgesOf(c))
}

func TestTheStylesOfAFlowchartAreIgnored(t *testing.T) {
	c := chart(t, "graph TD\nA --> B\nstyle A fill:#f9f\nclassDef hot fill:#f00\nclass A hot\n"+
		"linkStyle 0 stroke:#f00\naccTitle: Flow\naccDescr: A flow")

	assert.Len(t, c.GetNodes(), 2)
	assert.Len(t, c.GetEdges(), 1)
}

func TestTheHighlightMarksTheNodesOfItsIDs(t *testing.T) {
	c := chart(t, "graph TD\nA --> B --> C", "A", "C")

	assert.True(t, c.GetNodes()[0].GetHighlighted())
	assert.False(t, c.GetNodes()[1].GetHighlighted())
	assert.True(t, c.GetNodes()[2].GetHighlighted())
}

func TestAFlowchartHoldsAtMostMaxNodesAndMaxEdges(t *testing.T) {
	var nodes strings.Builder
	for i := range MaxNodes {
		fmt.Fprintf(&nodes, "N%d\n", i)
	}
	chart(t, "graph TD\n"+nodes.String())
	refused(t, "graph TD\n"+nodes.String()+"Extra", "at most 40 nodes, not 41")

	edges := "graph TD\n" + strings.Repeat("A --> B\n", MaxEdges)
	chart(t, edges)
	refused(t, edges+"A --> B", "at most 60 edges, not 61")
}

func TestAFlowchartRefusesWhatItDoesNotDraw(t *testing.T) {
	for mermaid, want := range map[string]string{
		"graph":                                     "the flowchart has no node",
		"graph XY\nA-->B":                           `line 1: the direction "XY" is none of TB, TD, BT, LR and RL`,
		"graph TD LR\nA-->B":                        "line 1: the header is graph and a direction",
		"graph TD\nsubgraph One\nA-->B":             "line 2: subgraphs are not drawn",
		"graph TD\nA-->B\nend":                      "line 3: subgraphs are not drawn",
		"graph TD\ndirection LR":                    "line 2: subgraphs are not drawn",
		"graph TD\nA-->B\nclick A call()":           "line 3: click is not supported",
		"graph TD\nA@{ shape: rect }":               "the shapes written A@{ … } are not supported",
		"graph TD\n--> B":                           "line 2: expected the id of a node",
		"graph TD\nA --> ":                          "line 2: expected the id of a node, at the end of",
		"graph TD\nA B":                             `line 2: expected an edge such as --> or the end of the statement, at "B"`,
		"graph TD\nA ~~~ B":                         "the invisible link ~~~ is not drawn",
		"graph TD\nA <--- B":                        "an edge that starts with < ends with >",
		"graph TD\nA[open --> B":                    "the label of a node is not closed with ]",
		"graph TD\nA[\"open] --> B":                 "a label in quotes is not closed",
		"graph TD\nA -->|open B":                    "the label of an edge is not closed with |",
		"graph TD\nA -- open B":                     "an edge with a label inside it is not closed",
		"graph TD\nA -- text -- B":                  "an edge with a label inside it ends with a head or a third line",
		"graph TD\nA -. open B":                     "a dotted edge with a label inside it is not closed",
		"graph TD\nA -.. B":                         "a dotted edge ends with -",
		"graph TD\nA[" + long() + "] --> B":         "line 2: a label has more than 160 characters",
		"graph TD\nA -->|" + long() + "| B":         "line 2: a label has more than 160 characters",
		"graph TD\nA -- " + long() + " --> B":       "line 2: a label has more than 160 characters",
		"graph TD\nA -. " + long() + " .-> B":       "line 2: a label has more than 160 characters",
		"graph TD\nA -- text --> B[" + long() + "]": "line 2: a label has more than 160 characters",
	} {
		t.Run(mermaid, func(t *testing.T) {
			refused(t, mermaid, want)
		})
	}
}

// long is a label one character too long.
func long() string {
	return strings.Repeat("a", MaxLabelLength+1)
}
