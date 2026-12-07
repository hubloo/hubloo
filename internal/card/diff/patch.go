package diff

import (
	"strconv"
	"strings"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// maxRanges is the most ranges of a diff an error lists for the agent to choose from.
const maxRanges = 10

// line is one line of the diff of a file: its kind, its text without its sign, its numbers before
// and after the change, zero where it has none, and at, where it stands among the numbers the
// agent names lines by.
type line struct {
	kind     hubloov1.DiffLineKind
	text     string
	old, new int
	at       int
}

// gap stands between two parts of an excerpt, for the unchanged lines the diff leaves out.
var gap = line{kind: hubloov1.DiffLineKind_DIFF_LINE_KIND_GAP}

// hunk is the lines of the diff of a file under one header "@@ -a,b +c,d @@".
type hunk []line

// hunks are the hunks of the diff of a file, in order.
type hunks []hunk

// parse reads the unified diff of one file, as git writes it, into its hunks. The headers of the
// file and the markers "\ No newline at end of file" are left out, and a hunk ends when the counts
// of its header are used up, so that a line of the file starting with "---" is never taken for a
// header, nor a header for a line.
//
// An added or unchanged line stands at its number after the change, and a removed line at the
// number of the line that follows it then. A file that holds no line after the change, deleted or
// emptied, has no such number: its lines stand at their numbers before.
func parse(unified string) hunks {
	var out hunks
	var oldLine, newLine, oldLeft, newLeft int
	byOld := false
	for raw := range strings.Lines(unified) {
		raw = strings.TrimRight(raw, "\r\n")
		switch {
		case strings.HasPrefix(raw, "@@ "):
			var ok bool
			if oldLine, oldLeft, newLine, newLeft, ok = header(raw); !ok {
				oldLeft, newLeft = 0, 0
				continue
			}
			byOld = newLeft == 0
			out = append(out, nil)
		case strings.HasPrefix(raw, `\`), oldLeft <= 0 && newLeft <= 0:
		case strings.HasPrefix(raw, "+"):
			out[len(out)-1] = append(out[len(out)-1], line{
				kind: hubloov1.DiffLineKind_DIFF_LINE_KIND_ADDITION, text: shown(raw[1:]), new: newLine, at: newLine,
			})
			newLine, newLeft = newLine+1, newLeft-1
		case strings.HasPrefix(raw, "-"):
			at := newLine
			if byOld {
				at = oldLine
			}
			out[len(out)-1] = append(out[len(out)-1], line{
				kind: hubloov1.DiffLineKind_DIFF_LINE_KIND_REMOVAL, text: shown(raw[1:]), old: oldLine, at: at,
			})
			oldLine, oldLeft = oldLine+1, oldLeft-1
		default:
			out[len(out)-1] = append(out[len(out)-1], line{
				kind: hubloov1.DiffLineKind_DIFF_LINE_KIND_CONTEXT, text: shown(strings.TrimPrefix(raw, " ")),
				old: oldLine, new: newLine, at: newLine,
			})
			oldLine, newLine, oldLeft, newLeft = oldLine+1, newLine+1, oldLeft-1, newLeft-1
		}
	}
	kept := out[:0]
	for _, h := range out {
		if len(h) > 0 {
			kept = append(kept, h)
		}
	}
	return kept
}

// header reads the header of a hunk, "@@ -40,6 +40,7 @@ func arm()": where each side starts and
// how many lines it counts.
func header(raw string) (oldStart, oldCount, newStart, newCount int, ok bool) {
	fields := strings.Fields(raw)
	if len(fields) < 3 || !strings.HasPrefix(fields[1], "-") || !strings.HasPrefix(fields[2], "+") {
		return 0, 0, 0, 0, false
	}
	oldStart, oldCount, okOld := span(fields[1][1:])
	newStart, newCount, okNew := span(fields[2][1:])
	return oldStart, oldCount, newStart, newCount, okOld && okNew
}

// span reads one side of the header of a hunk: "40,6" is 6 lines from line 40, "40" one line.
func span(s string) (start, count int, ok bool) {
	startText, countText, counted := strings.Cut(s, ",")
	start, err := strconv.Atoi(startText)
	if err != nil || start < 0 {
		return 0, 0, false
	}
	if !counted {
		return start, 1, true
	}
	count, err = strconv.Atoi(countText)
	if err != nil || count < 0 {
		return 0, 0, false
	}
	return start, count, true
}

// shown is the text of a line as the card keeps it: valid UTF-8, which protobuf requires of a
// string while git writes the bytes of the file, and cut to MaxLineLength characters.
func shown(s string) string {
	return text.Head(strings.ToValidUTF8(s, "�"), MaxLineLength)
}

// all returns every line of the diff, a gap between two hunks.
func (hs hunks) all() []line {
	var out []line
	for i, h := range hs {
		if i > 0 {
			out = append(out, gap)
		}
		out = append(out, h...)
	}
	return out
}

// cut returns the lines of the diff that stand from from to to, a gap between the lines of two
// hunks.
func (hs hunks) cut(from, to int) []line {
	var out []line
	for _, h := range hs {
		var kept []line
		for _, l := range h {
			if l.at >= from && l.at <= to {
				kept = append(kept, l)
			}
		}
		if len(kept) == 0 {
			continue
		}
		if len(out) > 0 {
			out = append(out, gap)
		}
		out = append(out, kept...)
	}
	return out
}

// ranges writes where the hunks stand, "12-18, 40-53", for the agent to choose its lines from.
func (hs hunks) ranges() string {
	parts := make([]string, 0, min(len(hs), maxRanges)+1)
	for i, h := range hs {
		if i == maxRanges {
			parts = append(parts, "and more")
			break
		}
		first, last := h[0].at, h[len(h)-1].at
		if first == last {
			parts = append(parts, strconv.Itoa(first))
		} else {
			parts = append(parts, strconv.Itoa(first)+"-"+strconv.Itoa(last))
		}
	}
	return strings.Join(parts, ", ")
}
