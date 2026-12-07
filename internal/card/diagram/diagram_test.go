package diagram

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// withMermaid returns the JSON of a diagram titled Flow holding mermaid.
func withMermaid(mermaid string) json.RawMessage {
	encoded, err := json.Marshal(mermaid)
	if err != nil {
		panic(err)
	}
	return json.RawMessage(`{"title":"Flow","mermaid":` + string(encoded) + `}`)
}

// build builds the card of mermaid, highlighting highlight.
func build(t *testing.T, mermaid string, highlight ...string) (card.Draft, error) {
	t.Helper()
	return kind{}.Build(t.Context(), &kindtest.FakeSite{}, input{Title: "Flow", Mermaid: mermaid, Highlight: highlight})
}

// refused fails t unless the card of mermaid is refused with an error the agent reads, holding want.
func refused(t *testing.T, mermaid, want string) {
	t.Helper()
	_, err := build(t, mermaid)
	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), want)
}

func TestTheDiagramKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"From a message to the agent","mermaid":"flowchart LR\n` +
			`App -- Unix socket --> Service\nService -- frames --> Runner\nRunner --> SDK[Agent SDK]\n` +
			`Service --> DB[(SQLite)]","highlight":["Runner"]}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"mermaid":"graph TD\nA-->B"}`),
			json.RawMessage(`{"title":"Flow"}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","mermaid":"graph TD\nA-->B"}`),
			withMermaid("graph TD\n" + strings.Repeat("A-->B\n", 1400)),
			withMermaid("pie\n\"a\": 1"),
			withMermaid("%% only a comment"),
			withMermaid("graph TD\nsubgraph One\nA-->B\nend"),
			json.RawMessage(`{"title":"Flow","mermaid":"graph TD\nA-->B","highlight":["C"]}`),
			json.RawMessage(`{"title":"Flow","mermaid":"graph TD\nA-->B","highlight":` +
				`["A","A","A","A","A","A","A","A","A"]}`),
			json.RawMessage(`{"title":"Flow","mermaid":"graph TD\nA-->B","color":"red"}`),
		},
		Body: func(d card.Draft) bool {
			chart := d.Body.Diagram.GetFlowchart()
			return chart != nil && len(chart.GetNodes()) == 5 && len(chart.GetEdges()) == 4 &&
				chart.GetNodes()[2].GetHighlighted() && strings.HasPrefix(d.Body.Diagram.GetSource(), "flowchart LR")
		},
	})
}

func TestTheDiagramIsTitledAndMarkedAsADiagram(t *testing.T) {
	d, err := build(t, "graph TD\nA-->B")

	require.NoError(t, err)
	assert.Equal(t, "Flow", d.Title)
	assert.Equal(t, "point.3.connected.trianglepath.dotted", d.Symbol)
	assert.Equal(t, "graph TD\nA-->B", d.Body.Diagram.GetSource())
}

func TestTheSourceIsKeptTrimmed(t *testing.T) {
	d, err := build(t, "\n  graph TD\nA-->B  \n")

	require.NoError(t, err)
	assert.Equal(t, "graph TD\nA-->B", d.Body.Diagram.GetSource())
}

func TestTheFallbackOfAFlowchartListsItsEdgesThenItsLoneNodes(t *testing.T) {
	d, err := build(t, "flowchart LR\nA[App<br>Mac] -- socket --> B[Service]\nB --- C\nB <--> D\nB --x E\nF[Alone]")

	require.NoError(t, err)
	assert.Equal(t, "App Mac → Service: socket\nService — C\nService ↔ D\nService ⇸ E\nAlone", d.Fallback)
}

func TestTheFallbackOfASequenceListsItsSteps(t *testing.T) {
	d, err := build(t, "sequenceDiagram\nparticipant A as App\nA->>S: send\nS-->>A: ok\nNote over A,S: done\nNote left of S: idle")

	require.NoError(t, err)
	assert.Equal(t, "App → S: send\nS → App: ok\n[App, S] done\n[S] idle", d.Fallback)
}

func TestTheFallbackOfASequenceWithoutStepsListsItsParticipants(t *testing.T) {
	d, err := build(t, "sequenceDiagram\nparticipant A as App\nactor U as User")

	require.NoError(t, err)
	assert.Equal(t, "App\nUser", d.Fallback)
}

func TestTheDiagramNamesItsTypeInTheFirstStatement(t *testing.T) {
	refused(t, "%% a comment\n\nstateDiagram-v2\n[*] --> A", `line 3: the diagram starts with flowchart, graph or sequenceDiagram, not "stateDiagram-v2"`)
}

func TestTheHighlightNamesAnIDOfTheDiagram(t *testing.T) {
	_, err := build(t, "graph TD\nA[Runner]-->B", "Runner")

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), `highlight names "Runner"`)
}

func TestTheHighlightIgnoresTheBlanksAroundAnID(t *testing.T) {
	d, err := build(t, "graph TD\nA-->B", " B ")

	require.NoError(t, err)
	nodes := d.Body.Diagram.GetFlowchart().GetNodes()
	assert.False(t, nodes[0].GetHighlighted())
	assert.True(t, nodes[1].GetHighlighted())
}

func TestALabelDecodesWhatMermaidEscapes(t *testing.T) {
	for raw, want := range map[string]string{
		`"quoted [label]"`:           "quoted [label]",
		"`markdown`":                 "markdown",
		"one<br>two<BR/>three<br />": "one\ntwo\nthree",
		"#quot;a#quot; #35; #9829;":  `"a" # ♥`,
		"#unknown; #0;":              "#unknown; #0;",
		"  spaced  ":                 "spaced",
	} {
		t.Run(raw, func(t *testing.T) {
			got, err := label(statement{line: 1}, raw)

			require.NoError(t, err)
			assert.Equal(t, want, got)
		})
	}
}

func TestALabelHoldsAtMostMaxLabelLengthCharacters(t *testing.T) {
	_, err := label(statement{line: 4}, strings.Repeat("é", MaxLabelLength))
	require.NoError(t, err)

	_, err = label(statement{line: 4}, strings.Repeat("é", MaxLabelLength+1))
	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "line 4")
}

func TestTheHeaderMayCarryTheFirstStatement(t *testing.T) {
	d, err := build(t, "graph LR;A-->B;B-->C")

	require.NoError(t, err)
	chart := d.Body.Diagram.GetFlowchart()
	assert.Equal(t, hubloov1.DiagramDirection_DIAGRAM_DIRECTION_LEFT_RIGHT, chart.GetDirection())
	assert.Len(t, chart.GetEdges(), 2)
}
