package claudecode

import (
	"encoding/json"
	"fmt"
	"strconv"
	"strings"
)

// maxDiffCells bounds the table of the line diff, 4 MiB of int32: past it, the old lines are all
// removed and the new ones all added, which stays a correct diff, only a coarser one.
const maxDiffCells = 1 << 20

// maxDiff is the size of a diff kept on its item.
const maxDiff = 256 << 10

// fileChange is what an edit or a write does to a file.
type fileChange struct {
	path    string
	added   int32
	removed int32
	diff    string
}

// editInput is the input of Edit, Write, NotebookEdit and MultiEdit.
type editInput struct {
	FilePath     string `json:"file_path"`
	NotebookPath string `json:"notebook_path"`
	OldString    string `json:"old_string"`
	NewString    string `json:"new_string"`
	Content      string `json:"content"`
	Edits        []struct {
		OldString string `json:"old_string"`
		NewString string `json:"new_string"`
	} `json:"edits"`
}

// changeFromInput computes the change of an Edit or a Write from its input alone. The lines of the
// hunks are counted from the edited text, the agent does not say where it lies in the file. A
// NotebookEdit names its notebook, whose cells make no line diff.
func changeFromInput(tool string, input json.RawMessage) (fileChange, bool) {
	var in editInput
	if json.Unmarshal(input, &in) != nil {
		return fileChange{}, false
	}
	if tool == "NotebookEdit" {
		return fileChange{path: in.NotebookPath}, in.NotebookPath != ""
	}
	if in.FilePath == "" {
		return fileChange{}, false
	}
	var hunks []hunk
	switch tool {
	case "Edit":
		hunks = []hunk{diffLines(splitLines(in.OldString), splitLines(in.NewString))}
	case "MultiEdit":
		// Not a tool of the current SDK: kept for the sessions older versions of the agent wrote.
		for _, e := range in.Edits {
			hunks = append(hunks, diffLines(splitLines(e.OldString), splitLines(e.NewString)))
		}
	case "Write":
		hunks = []hunk{diffLines(nil, splitLines(in.Content))}
	default:
		return fileChange{}, false
	}
	return render(in.FilePath, hunks), true
}

// structuredPatch is the patch the SDK reports in the result of Edit and Write, with the real
// positions of the hunks in the file.
type structuredPatch struct {
	FilePath        string `json:"filePath"`
	StructuredPatch []struct {
		OldStart int      `json:"oldStart"`
		OldLines int      `json:"oldLines"`
		NewStart int      `json:"newStart"`
		NewLines int      `json:"newLines"`
		Lines    []string `json:"lines"`
	} `json:"structuredPatch"`
}

// changeFromResult reads the change from the structured result of an Edit or a Write, when the SDK
// gave one.
func changeFromResult(result json.RawMessage) (fileChange, bool) {
	var patch structuredPatch
	if json.Unmarshal(result, &patch) != nil || patch.FilePath == "" || len(patch.StructuredPatch) == 0 {
		return fileChange{}, false
	}
	hunks := make([]hunk, 0, len(patch.StructuredPatch))
	for _, p := range patch.StructuredPatch {
		h := hunk{oldStart: p.OldStart, oldLines: p.OldLines, newStart: p.NewStart, newLines: p.NewLines, lines: p.Lines}
		for _, line := range p.Lines {
			switch {
			case strings.HasPrefix(line, "+"):
				h.added++
			case strings.HasPrefix(line, "-"):
				h.removed++
			}
		}
		hunks = append(hunks, h)
	}
	return render(patch.FilePath, hunks), true
}

// hunk is a hunk of a unified diff.
type hunk struct {
	oldStart, oldLines, newStart, newLines int
	lines                                  []string
	added, removed                         int32
}

// render writes the hunks as a unified diff.
func render(path string, hunks []hunk) fileChange {
	change := fileChange{path: path}
	var b strings.Builder
	fmt.Fprintf(&b, "--- %s\n+++ %s\n", path, path)
	for _, h := range hunks {
		fmt.Fprintf(&b, "@@ -%s +%s @@\n", span(h.oldStart, h.oldLines), span(h.newStart, h.newLines))
		for _, line := range h.lines {
			b.WriteString(line)
			b.WriteByte('\n')
		}
		change.added += h.added
		change.removed += h.removed
	}
	change.diff = cut(b.String(), maxDiff)
	return change
}

// span writes the range of a hunk the way diff does: an empty range starts on the line before.
func span(start, lines int) string {
	if lines == 0 {
		return fmt.Sprintf("%d,0", max(start-1, 0))
	}
	if lines == 1 {
		return strconv.Itoa(start)
	}
	return fmt.Sprintf("%d,%d", start, lines)
}

// splitLines splits text into lines, the final newline ending the last line rather than opening an
// empty one.
func splitLines(text string) []string {
	if text == "" {
		return nil
	}
	return strings.Split(strings.TrimSuffix(text, "\n"), "\n")
}

// diffLines diffs two lists of lines into one hunk, through their longest common subsequence.
func diffLines(older, newer []string) hunk {
	h := hunk{oldStart: 1, oldLines: len(older), newStart: 1, newLines: len(newer)}
	if len(older)*len(newer) > maxDiffCells {
		return replaceAll(h, older, newer)
	}
	// common[i][j] is the length of the longest common subsequence of older[i:] and newer[j:].
	common := make([][]int32, len(older)+1)
	for i := range common {
		common[i] = make([]int32, len(newer)+1)
	}
	for i := len(older) - 1; i >= 0; i-- {
		for j := len(newer) - 1; j >= 0; j-- {
			if older[i] == newer[j] {
				common[i][j] = common[i+1][j+1] + 1
			} else {
				common[i][j] = max(common[i+1][j], common[i][j+1])
			}
		}
	}
	i, j := 0, 0
	for i < len(older) || j < len(newer) {
		switch {
		case i < len(older) && j < len(newer) && older[i] == newer[j]:
			h.lines = append(h.lines, " "+older[i])
			i++
			j++
		case i < len(older) && (j == len(newer) || common[i+1][j] >= common[i][j+1]):
			h.lines = append(h.lines, "-"+older[i])
			h.removed++
			i++
		default:
			h.lines = append(h.lines, "+"+newer[j])
			h.added++
			j++
		}
	}
	return h
}

func replaceAll(h hunk, older, newer []string) hunk {
	for _, line := range older {
		h.lines = append(h.lines, "-"+line)
	}
	for _, line := range newer {
		h.lines = append(h.lines, "+"+line)
	}
	h.removed = int32(min(len(older), maxInt32)) //nolint:gosec // bounded just above
	h.added = int32(min(len(newer), maxInt32))   //nolint:gosec // bounded just above
	return h
}

const maxInt32 = 1<<31 - 1
