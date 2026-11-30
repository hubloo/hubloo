package claudecode

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestDiffLinesKeepsTheCommonLines(t *testing.T) {
	h := diffLines([]string{"a", "b", "c", "d"}, []string{"a", "x", "c", "d", "e"})

	assert.Equal(t, []string{" a", "-b", "+x", " c", " d", "+e"}, h.lines)
	assert.Equal(t, int32(2), h.added)
	assert.Equal(t, int32(1), h.removed)
}

func TestDiffLinesOfADeletion(t *testing.T) {
	h := diffLines([]string{"a", "b"}, nil)

	assert.Equal(t, []string{"-a", "-b"}, h.lines)
	assert.Equal(t, "@@ -1,2 +0,0 @@", strings.Split(render("f", []hunk{h}).diff, "\n")[2])
}

func TestDiffLinesOfHugeTextsReplacesEverything(t *testing.T) {
	older := strings.Split(strings.Repeat("o\n", 1100), "\n")
	newer := strings.Split(strings.Repeat("n\n", 1100), "\n")

	h := diffLines(older, newer)

	assert.Equal(t, int32(len(older)), h.removed)
	assert.Equal(t, int32(len(newer)), h.added)
	assert.Equal(t, "-o", h.lines[0])
	assert.Equal(t, "+n", h.lines[len(older)])
}

func TestSpanWritesRangesLikeDiff(t *testing.T) {
	assert.Equal(t, "0,0", span(1, 0))
	assert.Equal(t, "4,0", span(5, 0))
	assert.Equal(t, "7", span(7, 1))
	assert.Equal(t, "7,3", span(7, 3))
}

func TestSplitLinesIgnoresTheFinalNewline(t *testing.T) {
	assert.Nil(t, splitLines(""))
	assert.Equal(t, []string{"a", "b"}, splitLines("a\nb\n"))
	assert.Equal(t, []string{"a", ""}, splitLines("a\n\n"))
}

func TestChangeFromInputRefusesWhatIsNoEdit(t *testing.T) {
	_, ok := changeFromInput("Edit", json.RawMessage(`{"old_string":"a"}`))
	assert.False(t, ok)
	_, ok = changeFromInput("Edit", json.RawMessage(`not json`))
	assert.False(t, ok)
	_, ok = changeFromInput("Read", json.RawMessage(`{"file_path":"/a"}`))
	assert.False(t, ok)
}

func TestChangeFromResultNeedsAPatch(t *testing.T) {
	_, ok := changeFromResult(json.RawMessage(`"Error: nope"`))
	assert.False(t, ok)
	_, ok = changeFromResult(json.RawMessage(`{"filePath":"/a","structuredPatch":[]}`))
	assert.False(t, ok)
}

func TestChangeFromInputOfALegacyMultiEdit(t *testing.T) {
	change, ok := changeFromInput("MultiEdit", json.RawMessage(`{"file_path":"/a.go","edits":[`+
		`{"old_string":"package a\n","new_string":"package a\n\nimport \"strings\"\n"},`+
		`{"old_string":"\treturn \"/\"\n","new_string":"\tif ok {\n\t\treturn next\n\t}\n\treturn \"/\"\n"}]}`))

	assert.True(t, ok)
	assert.Equal(t, int32(5), change.added)
	assert.Equal(t, int32(0), change.removed)
	assert.Equal(t, 2, strings.Count(change.diff, "@@ -1 +1,"))
}

func TestChangeFromInputOfANotebookHasNoDiff(t *testing.T) {
	change, ok := changeFromInput("NotebookEdit", json.RawMessage(`{"notebook_path":"/n.ipynb","new_source":"x"}`))
	assert.True(t, ok)
	assert.Equal(t, fileChange{path: "/n.ipynb"}, change)
	_, ok = changeFromInput("NotebookEdit", json.RawMessage(`{"new_source":"x"}`))
	assert.False(t, ok)
}

func TestAHugeDiffIsCut(t *testing.T) {
	content, err := json.Marshal(map[string]string{"file_path": "/big.txt", "content": strings.Repeat("line\n", 100_000)})
	require.NoError(t, err)

	change, ok := changeFromInput("Write", content)

	assert.True(t, ok)
	assert.Equal(t, int32(100_000), change.added)
	assert.Less(t, len(change.diff), maxDiff+64)
	assert.Contains(t, change.diff, "bytes cut")
}
