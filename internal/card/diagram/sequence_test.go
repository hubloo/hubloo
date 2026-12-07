package diagram

import (
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// sequenceOf builds the sequence diagram of mermaid, failing t when it is refused.
func sequenceOf(t *testing.T, mermaid string, highlight ...string) *hubloov1.DiagramSequence {
	t.Helper()
	d, err := build(t, mermaid, highlight...)
	require.NoError(t, err)
	require.NotNil(t, d.Body.Diagram.GetSequence())
	return d.Body.Diagram.GetSequence()
}

// messageOf is a message of a sequence diagram as a test reads it: the names of its ends.
type messageOf struct {
	from, to, text string
	line           hubloov1.DiagramLine
	arrow          hubloov1.DiagramArrow
}

// messagesOf returns the messages of q with the names of their participants.
func messagesOf(q *hubloov1.DiagramSequence) []messageOf {
	var out []messageOf
	for _, step := range q.GetSteps() {
		if m := step.GetMessage(); m != nil {
			out = append(out, messageOf{
				from: q.GetParticipants()[m.GetFrom()].GetLabel(), to: q.GetParticipants()[m.GetTo()].GetLabel(),
				text: m.GetText(), line: m.GetLine(), arrow: m.GetArrow(),
			})
		}
	}
	return out
}

func TestTheParticipantsOfASequenceStandInTheOrderTheyAreNamed(t *testing.T) {
	q := sequenceOf(t, "sequenceDiagram\nparticipant S as Service<br>Go\nactor U as User\nU->>S: send\nS->>R: run\n"+
		"participant R as Runner")

	require.Len(t, q.GetParticipants(), 3)
	assert.Equal(t, "Service\nGo", q.GetParticipants()[0].GetLabel())
	assert.False(t, q.GetParticipants()[0].GetActor())
	assert.Equal(t, "User", q.GetParticipants()[1].GetLabel())
	assert.True(t, q.GetParticipants()[1].GetActor())
	assert.Equal(t, "Runner", q.GetParticipants()[2].GetLabel())
}

func TestAParticipantMayHaveSpacesAndDashesInItsID(t *testing.T) {
	q := sequenceOf(t, "sequenceDiagram\nparticipant Web App\nWeb App->>API-GW: call\nAPI-GW->>API-xyz: forward")

	assert.Equal(t, []messageOf{
		{"Web App", "API-GW", "call", solid, end},
		{"API-GW", "API-xyz", "forward", solid, end},
	}, messagesOf(q))
}

func TestTheMessagesOfASequenceAreStoredAsWritten(t *testing.T) {
	for written, want := range map[string]messageOf{
		"A->>B: call":           {"A", "B", "call", solid, end},
		"A-->>B: reply":         {"A", "B", "reply", dotted, end},
		"A->B: line":            {"A", "B", "line", solid, none},
		"A-->B: dots":           {"A", "B", "dots", dotted, none},
		"A-xB: lost":            {"A", "B", "lost", solid, cross},
		"A--xB: lost":           {"A", "B", "lost", dotted, cross},
		"A-)B: async":           {"A", "B", "async", solid, end},
		"A--)B: async":          {"A", "B", "async", dotted, end},
		"A<<->>B: both":         {"A", "B", "both", solid, both},
		"A<<-->>B: both":        {"A", "B", "both", dotted, both},
		"A ->> B : spaced":      {"A", "B", "spaced", solid, end},
		"A->>+B: activates":     {"A", "B", "activates", solid, end},
		"A-->>-B: ends":         {"A", "B", "ends", dotted, end},
		"A->>B":                 {"A", "B", "", solid, end},
		"A->>A: itself":         {"A", "A", "itself", solid, end},
		"A->>B: a: b; c":        {"A", "B", "a: b; c", solid, end},
		"A->>B: x<br>y":         {"A", "B", "x\ny", solid, end},
		"A->>B: #quot;q#quot;":  {"A", "B", `"q"`, solid, end},
		"A->>B: #quot;q#quot;;": {"A", "B", `"q"`, solid, end},
	} {
		t.Run(written, func(t *testing.T) {
			assert.Equal(t, []messageOf{want}, messagesOf(sequenceOf(t, "sequenceDiagram\n"+written)))
		})
	}
}

func TestTheNotesOfASequenceStandWhereTheyAreWritten(t *testing.T) {
	q := sequenceOf(t, "sequenceDiagram\nA->>B: hi\nC->>A: yo\nNote left of A: one\nnote right of B: two\n"+
		"Note over A: three\nNote over C,A: four")

	var notes []*hubloov1.DiagramNote
	for _, step := range q.GetSteps() {
		if n := step.GetNote(); n != nil {
			notes = append(notes, n)
		}
	}
	require.Len(t, notes, 4)
	assert.Equal(t, hubloov1.DiagramNotePlace_DIAGRAM_NOTE_PLACE_LEFT, notes[0].GetPlace())
	assert.Equal(t, []uint32{0, 0}, []uint32{notes[0].GetFrom(), notes[0].GetTo()})
	assert.Equal(t, hubloov1.DiagramNotePlace_DIAGRAM_NOTE_PLACE_RIGHT, notes[1].GetPlace())
	assert.Equal(t, []uint32{1, 1}, []uint32{notes[1].GetFrom(), notes[1].GetTo()})
	assert.Equal(t, hubloov1.DiagramNotePlace_DIAGRAM_NOTE_PLACE_OVER, notes[2].GetPlace())
	assert.Equal(t, "four", notes[3].GetText())
	assert.Equal(t, []uint32{0, 2}, []uint32{notes[3].GetFrom(), notes[3].GetTo()})
}

func TestTheStepsOfASequenceKeepTheirOrder(t *testing.T) {
	q := sequenceOf(t, "sequenceDiagram\nA->>B: one\nNote over B: two\nB-->>A: three")

	require.Len(t, q.GetSteps(), 3)
	assert.NotNil(t, q.GetSteps()[0].GetMessage())
	assert.NotNil(t, q.GetSteps()[1].GetNote())
	assert.Equal(t, "three", q.GetSteps()[2].GetMessage().GetText())
}

func TestTheDecorationsOfASequenceAreIgnored(t *testing.T) {
	q := sequenceOf(t, "sequenceDiagram\nautonumber\ntitle Flow\naccTitle: Flow\nA->>B: call;\nactivate B\n"+
		"deactivate B\n%% a comment")

	assert.Len(t, q.GetSteps(), 1)
	assert.Len(t, q.GetParticipants(), 2)
}

func TestTheHighlightMarksTheParticipantsOfItsIDs(t *testing.T) {
	q := sequenceOf(t, "sequenceDiagram\nparticipant R as Runner\nA->>R: run", "R")

	assert.True(t, q.GetParticipants()[0].GetHighlighted())
	assert.False(t, q.GetParticipants()[1].GetHighlighted())
}

func TestASequenceHoldsAtMostMaxParticipantsAndMaxSteps(t *testing.T) {
	var participants strings.Builder
	for i := range MaxParticipants {
		fmt.Fprintf(&participants, "participant P%d\n", i)
	}
	sequenceOf(t, "sequenceDiagram\n"+participants.String())
	refused(t, "sequenceDiagram\n"+participants.String()+"P0->>Extra: hi", "at most 8 participants")

	steps := "sequenceDiagram\n" + strings.Repeat("A->>B: hi\n", MaxSteps)
	sequenceOf(t, steps)
	refused(t, steps+"Note over A: one more", "at most 50 messages and notes")
}

func TestASequenceRefusesWhatItDoesNotDraw(t *testing.T) {
	for mermaid, want := range map[string]string{
		"sequenceDiagram":                               "the sequence diagram has no participant",
		"sequenceDiagram LR\nA->>B":                     "the header of a sequence diagram is sequenceDiagram alone",
		"sequenceDiagram\nloop Every minute":            "line 2: the block loop is not drawn",
		"sequenceDiagram\nA->>B: hi\nalt ok":            "line 3: the block alt is not drawn",
		"sequenceDiagram\nend":                          "the block end is not drawn",
		"sequenceDiagram\ncreate participant B":         "line 2: create is not drawn",
		"sequenceDiagram\nparticipant":                  "is not the id of a participant",
		"sequenceDiagram\nparticipant A:B":              "is not the id of a participant",
		"sequenceDiagram\nA hello B":                    `line 2: "A hello B" is neither a message`,
		"sequenceDiagram\n->>B: hi":                     "is neither a message",
		"sequenceDiagram\nNote A: hi":                   "a note stands left of, right of or over its participants",
		"sequenceDiagram\nNote over A":                  "a note is written Note over A: text",
		"sequenceDiagram\nNote over A,B,C: hi":          "a note stands by one participant, or over two",
		"sequenceDiagram\nNote left of A,B: hi":         "a note stands by one participant, or over two",
		"sequenceDiagram\nNote over A,: hi":             `"" is not the id of a participant`,
		"sequenceDiagram\nNote over A:  ":               "the note is empty",
		"sequenceDiagram\nNote over A: " + long():       "a label has more than 160 characters",
		"sequenceDiagram\nA->>B: " + long():             "a label has more than 160 characters",
		"sequenceDiagram\nparticipant A as " + long():   "a label has more than 160 characters",
		"sequenceDiagram\n" + long() + "->>B: hi":       "a label has more than 160 characters",
		"sequenceDiagram\nA->>" + long() + ": hi":       "a label has more than 160 characters",
		"sequenceDiagram\nNote over " + long() + ": hi": "a label has more than 160 characters",
	} {
		t.Run(excerpt(mermaid), func(t *testing.T) {
			refused(t, mermaid, want)
		})
	}
}
