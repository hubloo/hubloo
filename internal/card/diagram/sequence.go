package diagram

import (
	"strings"

	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// arrow is how Mermaid writes the line and the head of a message.
type arrow struct {
	token string
	line  hubloov1.DiagramLine
	arrow hubloov1.DiagramArrow
}

// arrows are the arrows of the messages, the longest first so that -->> is not read as -->.
var arrows = []arrow{
	{"<<-->>", hubloov1.DiagramLine_DIAGRAM_LINE_DOTTED, hubloov1.DiagramArrow_DIAGRAM_ARROW_BOTH},
	{"<<->>", hubloov1.DiagramLine_DIAGRAM_LINE_SOLID, hubloov1.DiagramArrow_DIAGRAM_ARROW_BOTH},
	{"-->>", hubloov1.DiagramLine_DIAGRAM_LINE_DOTTED, hubloov1.DiagramArrow_DIAGRAM_ARROW_END},
	{"->>", hubloov1.DiagramLine_DIAGRAM_LINE_SOLID, hubloov1.DiagramArrow_DIAGRAM_ARROW_END},
	{"--x", hubloov1.DiagramLine_DIAGRAM_LINE_DOTTED, hubloov1.DiagramArrow_DIAGRAM_ARROW_CROSS},
	{"-x", hubloov1.DiagramLine_DIAGRAM_LINE_SOLID, hubloov1.DiagramArrow_DIAGRAM_ARROW_CROSS},
	{"--)", hubloov1.DiagramLine_DIAGRAM_LINE_DOTTED, hubloov1.DiagramArrow_DIAGRAM_ARROW_END},
	{"-)", hubloov1.DiagramLine_DIAGRAM_LINE_SOLID, hubloov1.DiagramArrow_DIAGRAM_ARROW_END},
	{"-->", hubloov1.DiagramLine_DIAGRAM_LINE_DOTTED, hubloov1.DiagramArrow_DIAGRAM_ARROW_NONE},
	{"->", hubloov1.DiagramLine_DIAGRAM_LINE_SOLID, hubloov1.DiagramArrow_DIAGRAM_ARROW_NONE},
}

// ignored are the statements of a sequence diagram that change only how Mermaid decorates it, and
// its titles, which the title of the card gives.
var ignored = map[string]bool{
	"autonumber": true, "activate": true, "deactivate": true, "title": true, "acctitle": true, "accdescr": true,
}

// blocks are the statements that open or split a block of steps, which the app does not draw.
var blocks = map[string]bool{
	"loop": true, "alt": true, "else": true, "opt": true, "par": true, "and": true, "critical": true,
	"option": true, "break": true, "rect": true, "box": true, "end": true,
}

// sequence parses the statements of a sequence diagram into its participants and steps.
type sequence struct {
	diagram *hubloov1.DiagramSequence
	// ids are the indexes of the participants, by their id.
	ids map[string]uint32
	// marked are the ids to highlight, true once a participant has the id.
	marked map[string]bool
}

// parseSequence parses the sequence diagram whose header is header and whose statements are body,
// and highlights the participants whose ids highlight names.
func parseSequence(header statement, body []statement, highlight []string) (*hubloov1.DiagramSequence, error) {
	if header.text != "sequenceDiagram" {
		return nil, card.Invalid("line %d: the header of a sequence diagram is sequenceDiagram alone, not %q",
			header.line, excerpt(header.text))
	}
	q := &sequence{diagram: &hubloov1.DiagramSequence{}, ids: map[string]uint32{}, marked: highlights(highlight)}
	for _, s := range body {
		s.text = trimEnd(s.text)
		if err := q.statement(s); err != nil {
			return nil, err
		}
		if len(q.diagram.GetSteps()) > MaxSteps {
			return nil, card.Invalid("a sequence diagram holds at most %d messages and notes", MaxSteps)
		}
	}
	if len(q.diagram.GetParticipants()) == 0 {
		return nil, card.Invalid("the sequence diagram has no participant")
	}
	if err := unknownHighlight(q.marked, highlight); err != nil {
		return nil, err
	}
	return q.diagram, nil
}

// statement reads one statement of the sequence diagram.
func (q *sequence) statement(s statement) error {
	keyword, rest, _ := strings.Cut(s.text, " ")
	rest = strings.TrimSpace(rest)
	switch lower := strings.ToLower(strings.TrimSuffix(keyword, ":")); {
	case ignored[lower]:
		return nil
	case blocks[lower]:
		return card.Invalid("line %d: the block %s is not drawn: write its steps one after the other, without loop, "+
			"alt, opt, par, critical, break, rect, box or end", s.line, keyword)
	case lower == "create" || lower == "destroy":
		return card.Invalid("line %d: %s is not drawn: declare every participant at the start", s.line, keyword)
	case lower == "participant" || lower == "actor":
		return q.declare(s, rest, lower == "actor")
	case lower == "note":
		return q.note(s, rest)
	}
	return q.message(s)
}

// declare reads a participant or an actor: its id, then its name after as.
func (q *sequence) declare(s statement, rest string, actor bool) error {
	id, name, named := strings.Cut(rest, " as ")
	id = strings.TrimSpace(id)
	if !validID(id) {
		return card.Invalid("line %d: %q is not the id of a participant: write participant Id or participant Id as Name",
			s.line, excerpt(rest))
	}
	index, err := q.participant(s, id)
	if err != nil {
		return err
	}
	p := q.diagram.GetParticipants()[index]
	p.Actor = actor
	if named {
		text, err := label(s, name)
		if err != nil {
			return err
		}
		if text != "" {
			p.Label = text
		}
	}
	return nil
}

// note reads a note: left of A, right of A, over A or over A,B, then its text after a colon.
func (q *sequence) note(s statement, rest string) error {
	where, raw, found := strings.Cut(rest, ":")
	if !found {
		return card.Invalid("line %d: a note is written Note over A: text", s.line)
	}
	place := hubloov1.DiagramNotePlace_DIAGRAM_NOTE_PLACE_OVER
	lower := strings.ToLower(where)
	switch {
	case strings.HasPrefix(lower, "left of "):
		place, where = hubloov1.DiagramNotePlace_DIAGRAM_NOTE_PLACE_LEFT, where[len("left of "):]
	case strings.HasPrefix(lower, "right of "):
		place, where = hubloov1.DiagramNotePlace_DIAGRAM_NOTE_PLACE_RIGHT, where[len("right of "):]
	case strings.HasPrefix(lower, "over "):
		where = where[len("over "):]
	default:
		return card.Invalid("line %d: a note stands left of, right of or over its participants, as Note over A: text", s.line)
	}
	names := strings.Split(where, ",")
	if len(names) > 2 || (len(names) == 2 && place != hubloov1.DiagramNotePlace_DIAGRAM_NOTE_PLACE_OVER) {
		return card.Invalid("line %d: a note stands by one participant, or over two: Note over A,B: text", s.line)
	}
	indexes := make([]uint32, 0, len(names))
	for _, name := range names {
		name = strings.TrimSpace(name)
		if !validID(name) {
			return card.Invalid("line %d: %q is not the id of a participant", s.line, excerpt(name))
		}
		index, err := q.participant(s, name)
		if err != nil {
			return err
		}
		indexes = append(indexes, index)
	}
	text, err := label(s, raw)
	if err != nil {
		return err
	}
	if text == "" {
		return card.Invalid("line %d: the note is empty", s.line)
	}
	from, to := indexes[0], indexes[len(indexes)-1]
	if from > to {
		from, to = to, from
	}
	q.diagram.Steps = append(q.diagram.Steps, &hubloov1.DiagramStep{Step: &hubloov1.DiagramStep_Note{
		Note: &hubloov1.DiagramNote{From: from, To: to, Place: place, Text: text},
	}})
	return nil
}

// message reads a message: its sender, its arrow, its receiver, then its text after a colon. The
// marks + and - of an activation are dropped.
func (q *sequence) message(s statement) error {
	ends, raw, _ := strings.Cut(s.text, ":")
	for i := range len(ends) {
		for _, a := range arrows {
			if !strings.HasPrefix(ends[i:], a.token) {
				continue
			}
			from := strings.TrimSpace(ends[:i])
			to := strings.TrimSpace(strings.TrimLeft(strings.TrimSpace(ends[i+len(a.token):]), "+-"))
			if !validID(from) || !validID(to) {
				continue
			}
			return q.send(s, from, to, a, raw)
		}
	}
	return card.Invalid("line %d: %q is neither a message such as A->>B: text, a note nor a participant",
		s.line, excerpt(s.text))
}

// send adds the message from from to to, with the line and the head of a, and the text raw.
func (q *sequence) send(s statement, from, to string, a arrow, raw string) error {
	sender, err := q.participant(s, from)
	if err != nil {
		return err
	}
	receiver, err := q.participant(s, to)
	if err != nil {
		return err
	}
	text, err := label(s, raw)
	if err != nil {
		return err
	}
	q.diagram.Steps = append(q.diagram.Steps, &hubloov1.DiagramStep{Step: &hubloov1.DiagramStep_Message{
		Message: &hubloov1.DiagramMessage{From: sender, To: receiver, Text: text, Line: a.line, Arrow: a.arrow},
	}})
	return nil
}

// participant returns the index of the participant id, which it adds, named after its id, when the
// diagram does not hold it yet.
func (q *sequence) participant(s statement, id string) (uint32, error) {
	if index, ok := q.ids[id]; ok {
		return index, nil
	}
	if len(q.diagram.GetParticipants()) == MaxParticipants {
		return 0, card.Invalid("line %d: a sequence diagram holds at most %d participants", s.line, MaxParticipants)
	}
	name, err := label(s, id)
	if err != nil {
		return 0, err
	}
	index := uint32(len(q.diagram.GetParticipants())) //nolint:gosec // MaxParticipants keeps the count small.
	q.ids[id] = index
	p := &hubloov1.DiagramParticipant{Label: name}
	if _, wanted := q.marked[id]; wanted {
		q.marked[id] = true
		p.Highlighted = true
	}
	q.diagram.Participants = append(q.diagram.Participants, p)
	return index, nil
}

// validID tells whether id may name a participant: not empty, and without the characters that
// separate the parts of a statement or start an arrow.
func validID(id string) bool {
	return id != "" && !strings.ContainsAny(id, ":;,<>+\"") && !strings.Contains(id, "--") &&
		!strings.HasPrefix(id, "-") && !strings.HasSuffix(id, "-") && !strings.Contains(id, "@{") &&
		!strings.Contains(id, "->")
}
