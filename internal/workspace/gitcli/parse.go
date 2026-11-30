package gitcli

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"strconv"
	"strings"
)

// status is what git status --porcelain=v2 --branch -z tells.
type status struct {
	oid       string
	branch    string
	upstream  string
	ahead     int
	behind    int
	untracked []string
}

// unbornOID is the oid git status shows before the first commit.
const unbornOID = "(initial)"

// detachedHead is the branch git status shows when HEAD is detached.
const detachedHead = "(detached)"

// parseStatus reads the output of git status --porcelain=v2 --branch -z: its headers and its
// untracked files, the only entries the state needs.
func parseStatus(out string) (status, error) {
	var st status
	fields := strings.Split(out, "\x00")
	for i := 0; i < len(fields); i++ {
		field := fields[i]
		switch {
		case strings.HasPrefix(field, "# "):
			if err := st.header(field[2:]); err != nil {
				return status{}, err
			}
		case strings.HasPrefix(field, "? "):
			st.untracked = append(st.untracked, field[2:])
		case strings.HasPrefix(field, "2 "):
			// A rename or a copy carries its original path in the next field.
			i++
		}
	}
	return st, nil
}

func (s *status) header(line string) error {
	key, value, _ := strings.Cut(line, " ")
	switch key {
	case "branch.oid":
		s.oid = value
	case "branch.head":
		s.branch = value
	case "branch.upstream":
		s.upstream = value
	case "branch.ab":
		var err error
		if s.ahead, s.behind, err = parseAheadBehind(value); err != nil {
			return err
		}
	}
	return nil
}

// parseAheadBehind reads "+<ahead> -<behind>".
func parseAheadBehind(value string) (ahead, behind int, err error) {
	a, b, ok := strings.Cut(value, " ")
	if !ok || !strings.HasPrefix(a, "+") || !strings.HasPrefix(b, "-") {
		return 0, 0, fmt.Errorf("read ahead and behind from %q", value)
	}
	if ahead, err = strconv.Atoi(a[1:]); err != nil {
		return 0, 0, fmt.Errorf("read ahead from %q: %w", value, err)
	}
	if behind, err = strconv.Atoi(b[1:]); err != nil {
		return 0, 0, fmt.Errorf("read behind from %q: %w", value, err)
	}
	return ahead, behind, nil
}

// parseNumstat sums the lines added and removed of git diff --numstat. A binary file, shown as
// "-", counts no line.
func parseNumstat(out string) (added, removed int, err error) {
	for line := range strings.Lines(out) {
		line = strings.TrimRight(line, "\n")
		if line == "" {
			continue
		}
		parts := strings.SplitN(line, "\t", 3)
		if len(parts) < 3 {
			return 0, 0, fmt.Errorf("read the numstat line %q", line)
		}
		a, err := numstatCount(parts[0])
		if err != nil {
			return 0, 0, err
		}
		r, err := numstatCount(parts[1])
		if err != nil {
			return 0, 0, err
		}
		added += a
		removed += r
	}
	return added, removed, nil
}

func numstatCount(field string) (int, error) {
	if field == "-" {
		return 0, nil
	}
	n, err := strconv.Atoi(field)
	if err != nil || n < 0 {
		return 0, fmt.Errorf("read the numstat count %q", field)
	}
	return n, nil
}

// binarySniff is how much of a file git reads to tell a binary file, which holds a NUL byte there.
const binarySniff = 8000

// countLines counts the lines of a text file the way git diff counts the lines of a new file: a
// last line without a newline counts too. A binary file counts no line.
func countLines(r io.Reader) (int, error) {
	buf := make([]byte, 32*1024)
	lines, read := 0, 0
	var last byte
	for {
		n, err := r.Read(buf)
		chunk := buf[:n]
		if read < binarySniff {
			sniff := chunk[:min(n, binarySniff-read)]
			if bytes.IndexByte(sniff, 0) >= 0 {
				return 0, nil
			}
		}
		read += n
		lines += bytes.Count(chunk, []byte{'\n'})
		if len(chunk) > 0 {
			last = chunk[len(chunk)-1]
		}
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return 0, fmt.Errorf("read the file: %w", err)
		}
	}
	if read > 0 && last != '\n' {
		lines++
	}
	return lines, nil
}
