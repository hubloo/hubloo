package diagram

import (
	"regexp"
	"strconv"
	"strings"

	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// statement is a line of the Mermaid, without its blanks around it, and the number of the line it
// stands on, which the errors name.
type statement struct {
	line int
	text string
}

// split returns the first statement of source, the header naming the type of the diagram, and the
// statements after it. Blank lines and the comments of Mermaid, the lines starting with %%, are
// left out; a header may end with a semicolon and a first statement, as in graph TD;A-->B.
func split(source string) (header statement, body []statement) {
	for i, raw := range strings.Split(strings.ReplaceAll(source, "\r\n", "\n"), "\n") {
		trimmed := strings.TrimSpace(raw)
		if trimmed == "" || strings.HasPrefix(trimmed, "%%") {
			continue
		}
		s := statement{line: i + 1, text: trimmed}
		if header.text != "" {
			body = append(body, s)
			continue
		}
		head, rest, found := strings.Cut(trimmed, ";")
		header = statement{line: s.line, text: strings.TrimSpace(head)}
		if rest = strings.TrimSpace(rest); found && rest != "" {
			body = append(body, statement{line: s.line, text: rest})
		}
	}
	return header, body
}

// entity is a character Mermaid writes as an entity in a label: #quot; or #35;.
var entity = regexp.MustCompile(`#([a-zA-Z]+|[0-9]+);`)

// lineBreak is the HTML line break Mermaid writes in a label.
var lineBreak = regexp.MustCompile(`(?i)<br\s*/?>`)

// entities are the named entities a label decodes.
var entities = map[string]string{"quot": `"`, "amp": "&", "lt": "<", "gt": ">", "nbsp": " ", "apos": "'"}

// label returns the text of a label of the statement s as the app draws it: its quotes and the
// backticks of a Markdown string removed, its <br> turned into line breaks, its entities decoded,
// its lines trimmed. The label is refused when it is longer than MaxLabelLength.
func label(s statement, raw string) (string, error) {
	t := strings.TrimSpace(raw)
	if len(t) >= 2 && t[0] == '"' && t[len(t)-1] == '"' {
		t = strings.TrimSpace(t[1 : len(t)-1])
	}
	if len(t) >= 2 && t[0] == '`' && t[len(t)-1] == '`' {
		t = strings.TrimSpace(t[1 : len(t)-1])
	}
	t = lineBreak.ReplaceAllString(t, "\n")
	t = entity.ReplaceAllStringFunc(t, func(match string) string {
		name := match[1 : len(match)-1]
		if decoded, ok := entities[strings.ToLower(name)]; ok {
			return decoded
		}
		if code, err := strconv.Atoi(name); err == nil && code > 0 && code <= 0x10FFFF {
			return string(rune(code))
		}
		return match
	})
	lines := strings.Split(t, "\n")
	kept := lines[:0]
	for _, l := range lines {
		if l = strings.TrimSpace(l); l != "" {
			kept = append(kept, l)
		}
	}
	t = strings.Join(kept, "\n")
	if !text.Fits(t, MaxLabelLength) {
		return "", card.Invalid("line %d: a label has more than %d characters", s.line, MaxLabelLength)
	}
	return t, nil
}

// entityAtEnd is an entity ending a statement, whose semicolon is no end of the statement.
var entityAtEnd = regexp.MustCompile(`#([a-zA-Z]+|[0-9]+);$`)

// trimEnd returns the statement t without the semicolon Mermaid allows at its end, unless the
// semicolon ends an entity.
func trimEnd(t string) string {
	if !strings.HasSuffix(t, ";") || entityAtEnd.MatchString(t) {
		return t
	}
	return strings.TrimSpace(strings.TrimSuffix(t, ";"))
}

// excerpt is the start of a text an error quotes, so that the error stays short.
func excerpt(s string) string {
	return text.Head(s, 40)
}
