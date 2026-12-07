package diff

import (
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

func TestAHeaderWithoutCountsCountsOneLine(t *testing.T) {
	parsed := parse("@@ -7 +7 @@\n-old\n+new\n")

	require.Len(t, parsed, 1)
	assert.Equal(t, []line{
		{kind: hubloov1.DiffLineKind_DIFF_LINE_KIND_REMOVAL, text: "old", old: 7, at: 7},
		{kind: hubloov1.DiffLineKind_DIFF_LINE_KIND_ADDITION, text: "new", new: 7, at: 7},
	}, []line(parsed[0]))
	assert.Equal(t, "7", parsed.ranges())
}

func TestALineThatLooksLikeAHeaderInsideAHunkIsALine(t *testing.T) {
	parsed := parse("--- a/notes.md\n+++ b/notes.md\n@@ -1,2 +1,2 @@\n--- a rule\n+++ a title\n \n")

	require.Len(t, parsed, 1)
	h := parsed[0]
	require.Len(t, h, 3)
	assert.Equal(t, "-- a rule", h[0].text)
	assert.Equal(t, hubloov1.DiffLineKind_DIFF_LINE_KIND_REMOVAL, h[0].kind)
	assert.Equal(t, "++ a title", h[1].text)
	assert.Equal(t, hubloov1.DiffLineKind_DIFF_LINE_KIND_ADDITION, h[1].kind)
}

func TestTheLinesPastAHunkAreLeftOut(t *testing.T) {
	parsed := parse("@@ -1 +1 @@\n-a\n+b\n-stray\n+stray\n")

	require.Len(t, parsed, 1)
	assert.Len(t, parsed[0], 2)
}

func TestAMalformedHeaderSkipsItsHunk(t *testing.T) {
	parsed := parse("@@ -x +1 @@\n+skipped\n@@ +1 -1 @@\n+skipped\n@@ -3,1 +3,1 @@\n-kept\n+kept\n")

	require.Len(t, parsed, 1)
	assert.Equal(t, 3, parsed[0][0].old)
}

func TestTheTextOfALineIsValidCutAndWithoutItsCarriageReturn(t *testing.T) {
	long := strings.Repeat("é", MaxLineLength+20)
	parsed := parse("@@ -1,0 +1,3 @@\n+caf\xe9\r\n+" + long + "\n+\n")

	require.Len(t, parsed, 1)
	h := parsed[0]
	assert.Equal(t, "caf�", h[0].text)
	assert.Equal(t, MaxLineLength, text.Length(h[1].text))
	assert.Empty(t, h[2].text)
}

func TestAnUnchangedLineWithoutItsSpaceIsStillALine(t *testing.T) {
	parsed := parse("@@ -1,3 +1,3 @@\n a\n\n-b\n+c\n")

	require.Len(t, parsed, 1)
	assert.Equal(t, hubloov1.DiffLineKind_DIFF_LINE_KIND_CONTEXT, parsed[0][1].kind)
	assert.Equal(t, 2, parsed[0][1].new)
}

func TestTheRangesOfManyHunksEndWithAndMore(t *testing.T) {
	var b strings.Builder
	for i := range maxRanges + 2 {
		start := i*10 + 1
		fmt.Fprintf(&b, "@@ -%d,2 +%d,2 @@\n a\n-b\n+c\n", start, start)
	}

	ranges := parse(b.String()).ranges()

	assert.True(t, strings.HasPrefix(ranges, "1-2, 11-12, "), ranges)
	assert.True(t, strings.HasSuffix(ranges, "91-92, and more"), ranges)
}

func TestAnEmptyDiffHasNoHunk(t *testing.T) {
	assert.Empty(t, parse(""))
	assert.Empty(t, parse("diff --git a/x b/x\nsimilarity index 100%\nrename from y\nrename to x\n"))
	assert.Empty(t, parse("@@ -1,0 +1,0 @@\n"))
}
