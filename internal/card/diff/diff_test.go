package diff

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// idle is the change of a file in two hunks: lines 41 to 44 replace line 41 of before, and the
// line that stood before line 95 is removed.
var idle = card.FileChange{
	Path: "internal/executor/idle.go", Status: "modified", Added: 4, Removed: 2,
	Diff: "diff --git a/internal/executor/idle.go b/internal/executor/idle.go\n" +
		"index 1111111..2222222 100644\n" +
		"--- a/internal/executor/idle.go\n" +
		"+++ b/internal/executor/idle.go\n" +
		"@@ -38,7 +38,10 @@ type watcher struct {\n" +
		" }\n" +
		" \n" +
		" func (w *watcher) arm(s Session) {\n" +
		"-\tdeadline := s.CreatedAt.Add(cacheTTL)\n" +
		"+\tdeadline := s.LastTurnEndedAt.Add(cacheTTL - margin)\n" +
		"+\tif !s.Compactable {\n" +
		"+\t\treturn\n" +
		"+\t}\n" +
		" \tw.timers[s.ID] = time.AfterFunc(time.Until(deadline), w.fire)\n" +
		" }\n" +
		" \n" +
		"@@ -90,4 +93,3 @@ func (w *watcher) stop() {\n" +
		" \tfor id, t := range w.timers {\n" +
		" \t\tt.Stop()\n" +
		"-\t\tdelete(w.timers, id)\n" +
		" \t}\n",
}

// session is a new file of two lines that git does not know yet, as Site.Diff writes its patch.
var session = card.FileChange{
	Path: "apps/runner/src/compact.ts", Status: "untracked", Added: 2,
	Diff: "diff --git a/apps/runner/src/compact.ts b/apps/runner/src/compact.ts\n" +
		"new file mode 100644\n" +
		"--- /dev/null\n" +
		"+++ b/apps/runner/src/compact.ts\n" +
		"@@ -0,0 +1,2 @@\n" +
		"+const compactable = !this.pendingTool;\n" +
		"+this.send({ kind: \"idle\", compactable });\n" +
		"\\ No newline at end of file\n",
}

// gone is a deleted file of three lines.
var gone = card.FileChange{
	Path: "internal/executor/legacy.go", Status: "deleted", Removed: 3,
	Diff: "diff --git a/internal/executor/legacy.go b/internal/executor/legacy.go\n" +
		"deleted file mode 100644\n" +
		"--- a/internal/executor/legacy.go\n" +
		"+++ /dev/null\n" +
		"@@ -1,3 +0,0 @@\n" +
		"-package executor\n" +
		"-\n" +
		"-const legacy = true\n",
}

// logo is a binary file, whose change has no diff.
var logo = card.FileChange{Path: "assets/logo.png", Status: "modified"}

// long is a new file of 50 lines.
var long = newFile("internal/executor/long.go", 50)

// newFile is the change of a new file of n lines.
func newFile(p string, n int) card.FileChange {
	var b strings.Builder
	fmt.Fprintf(&b, "diff --git a/%[1]s b/%[1]s\nnew file mode 100644\n--- /dev/null\n+++ b/%[1]s\n@@ -0,0 +1,%[2]d @@\n", p, n)
	for i := range n {
		fmt.Fprintf(&b, "+line %d\n", i+1)
	}
	return card.FileChange{Path: p, Status: "added", Added: n, Diff: b.String()}
}

// worksite is a worksite of five changed files.
func worksite() *kindtest.FakeSite {
	return &kindtest.FakeSite{Changes: []card.FileChange{logo, session, idle, long, gone}}
}

// withExcerpt returns the JSON of a card holding the one excerpt given.
func withExcerpt(excerpt string) json.RawMessage {
	return json.RawMessage(`{"title":"Review","excerpts":[` + excerpt + `]}`)
}

// build builds the card of in over worksite().
func build(t *testing.T, in input) (card.Draft, error) {
	t.Helper()
	return kind{}.Build(t.Context(), worksite(), in)
}

// shape writes the lines of an excerpt as kind letters and numbers, "c40 r41 a41 g", to compare
// them at a glance.
func shape(e *hubloov1.DiffExcerpt) string {
	parts := make([]string, 0, len(e.GetLines()))
	for _, l := range e.GetLines() {
		switch l.GetKind() {
		case hubloov1.DiffLineKind_DIFF_LINE_KIND_CONTEXT:
			parts = append(parts, fmt.Sprintf("c%d/%d", l.GetOldNumber(), l.GetNewNumber()))
		case hubloov1.DiffLineKind_DIFF_LINE_KIND_ADDITION:
			parts = append(parts, fmt.Sprintf("a%d", l.GetNewNumber()))
		case hubloov1.DiffLineKind_DIFF_LINE_KIND_REMOVAL:
			parts = append(parts, fmt.Sprintf("r%d", l.GetOldNumber()))
		case hubloov1.DiffLineKind_DIFF_LINE_KIND_GAP:
			parts = append(parts, "g")
		case hubloov1.DiffLineKind_DIFF_LINE_KIND_UNSPECIFIED:
			parts = append(parts, "?")
		}
	}
	return strings.Join(parts, " ")
}

func TestTheDiffKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"The 2 changes to review","excerpts":[` +
			`{"path":"internal/executor/idle.go","lines":[40,46],"note":"The deadline starts at the end of the last turn."},` +
			`{"path":"apps/runner/src/compact.ts"}]}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"excerpts":[{"path":"internal/executor/idle.go"}]}`),
			json.RawMessage(`{"title":"Review","excerpts":[]}`),
			json.RawMessage(`{"title":"Review","excerpts":[` + strings.Repeat(`{"path":"internal/executor/idle.go"},`, 6) +
				`{"path":"internal/executor/idle.go"}]}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","excerpts":[{"path":"internal/executor/idle.go"}]}`),
			withExcerpt(`{"path":" "}`),
			withExcerpt(`{"path":"` + strings.Repeat("a", 1001) + `"}`),
			withExcerpt(`{"path":"../secrets.txt"}`),
			withExcerpt(`{"path":"/etc/passwd"}`),
			withExcerpt(`{"path":"internal/executor/idle.go","lines":[46,40]}`),
			withExcerpt(`{"path":"internal/executor/idle.go","lines":[0,4]}`),
			withExcerpt(`{"path":"internal/executor/idle.go","lines":[40]}`),
			withExcerpt(`{"path":"internal/executor/idle.go","lines":[]}`),
			withExcerpt(`{"path":"internal/executor/idle.go","note":"` + strings.Repeat("a", 501) + `"}`),
			withExcerpt(`{"path":"README.md"}`),
			withExcerpt(`{"path":"internal/executor/idle.go","lines":[1,30]}`),
			withExcerpt(`{"path":"internal/executor/idle.go","lines":[38,39]}`),
			withExcerpt(`{"path":"assets/logo.png"}`),
			withExcerpt(`{"path":"internal/executor/long.go"}`),
			withExcerpt(`{"path":"internal/executor/idle.go","code":"+fake line"}`),
		},
		Body: func(d card.Draft) bool {
			b := d.Body.Diff
			return b != nil && len(b.GetExcerpts()) == 2 && b.GetChangedFiles() == 5 &&
				b.GetExcerpts()[0].GetNote() != "" && len(b.GetExcerpts()[1].GetLines()) == 2
		},
		Site: worksite(),
	})
}

func TestAnExcerptShowsTheLinesOfItsRangeAsGitWroteThem(t *testing.T) {
	d, err := build(t, input{Title: "Review", Excerpts: []excerpt{{Path: "internal/executor/idle.go", Lines: []int{40, 46}}}})

	require.NoError(t, err)
	e := d.Body.Diff.GetExcerpts()[0]
	assert.Equal(t, "c40/40 r41 a41 a42 a43 a44 c42/45 c43/46", shape(e))
	assert.Equal(t, "\tdeadline := s.CreatedAt.Add(cacheTTL)", e.GetLines()[1].GetText())
	assert.Equal(t, "\tdeadline := s.LastTurnEndedAt.Add(cacheTTL - margin)", e.GetLines()[2].GetText())
	assert.Equal(t, hubloov1.DiffFileStatus_DIFF_FILE_STATUS_MODIFIED, e.GetStatus())
	assert.Equal(t, int32(4), e.GetAdded())
	assert.Equal(t, int32(2), e.GetRemoved())
}

func TestAnExcerptWithoutLinesShowsTheWholeDiffAGapBetweenItsHunks(t *testing.T) {
	d, err := build(t, input{Title: "Review", Excerpts: []excerpt{{Path: "internal/executor/idle.go"}}})

	require.NoError(t, err)
	assert.Equal(t,
		"c38/38 c39/39 c40/40 r41 a41 a42 a43 a44 c42/45 c43/46 c44/47 g c90/93 c91/94 r92 c93/95",
		shape(d.Body.Diff.GetExcerpts()[0]))
}

func TestAnExcerptAcrossTwoHunksCutsEachAndPutsAGapBetween(t *testing.T) {
	d, err := build(t, input{Title: "Review", Excerpts: []excerpt{{Path: "internal/executor/idle.go", Lines: []int{44, 95}}}})

	require.NoError(t, err)
	assert.Equal(t, "a44 c42/45 c43/46 c44/47 g c90/93 c91/94 r92 c93/95", shape(d.Body.Diff.GetExcerpts()[0]))
}

func TestARemovedLineStandsAtTheLineThatFollowsIt(t *testing.T) {
	d, err := build(t, input{Title: "Review", Excerpts: []excerpt{{Path: "internal/executor/idle.go", Lines: []int{95, 95}}}})

	require.NoError(t, err)
	assert.Equal(t, "r92 c93/95", shape(d.Body.Diff.GetExcerpts()[0]))
}

func TestTheLinesOfADeletedFileAreNumberedAsTheyWere(t *testing.T) {
	d, err := build(t, input{Title: "Review", Excerpts: []excerpt{{Path: "internal/executor/legacy.go", Lines: []int{2, 3}}}})

	require.NoError(t, err)
	e := d.Body.Diff.GetExcerpts()[0]
	assert.Equal(t, "r2 r3", shape(e))
	assert.Equal(t, hubloov1.DiffFileStatus_DIFF_FILE_STATUS_DELETED, e.GetStatus())
}

func TestANewFileLeavesOutTheMarkerOfItsLastLine(t *testing.T) {
	d, err := build(t, input{Title: "Review", Excerpts: []excerpt{{Path: "apps/runner/src/compact.ts"}}})

	require.NoError(t, err)
	e := d.Body.Diff.GetExcerpts()[0]
	assert.Equal(t, "a1 a2", shape(e))
	assert.Equal(t, `this.send({ kind: "idle", compactable });`, e.GetLines()[1].GetText())
	assert.Equal(t, hubloov1.DiffFileStatus_DIFF_FILE_STATUS_UNTRACKED, e.GetStatus())
}

func TestThePathOfAnExcerptIsCleaned(t *testing.T) {
	d, err := build(t, input{Title: "Review", Excerpts: []excerpt{{Path: " ./internal//executor/idle.go ", Lines: []int{41, 41}}}})

	require.NoError(t, err)
	assert.Equal(t, "internal/executor/idle.go", d.Body.Diff.GetExcerpts()[0].GetPath())
}

func TestTheCardCountsTheWholeChange(t *testing.T) {
	d, err := build(t, input{Title: "Review", Excerpts: []excerpt{{Path: "apps/runner/src/compact.ts"}}})

	require.NoError(t, err)
	b := d.Body.Diff
	assert.Equal(t, int32(5), b.GetChangedFiles())
	assert.Equal(t, int32(4+2+50), b.GetAdded())
	assert.Equal(t, int32(2+3), b.GetRemoved())
	assert.False(t, b.GetTruncated())
}

func TestTheRefusalOfARangeNamesWhereTheDiffStands(t *testing.T) {
	_, err := build(t, input{Title: "Review", Excerpts: []excerpt{{Path: "internal/executor/idle.go", Lines: []int{1, 30}}}})

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.True(t, strings.HasPrefix(err.Error(), "excerpt 1: "), err.Error())
	assert.Contains(t, err.Error(), `lines 1 to 30 of "internal/executor/idle.go" hold no changed line`)
	assert.Contains(t, err.Error(), "its diff covers lines 38-47, 93-95")
}

func TestTheRefusalOfALongExcerptAsksForItsLines(t *testing.T) {
	_, err := build(t, input{Title: "Review", Excerpts: []excerpt{{Path: "internal/executor/long.go"}}})

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "makes 50 lines of diff, past 40")
	assert.Contains(t, err.Error(), "covers lines 1-50")
}

func TestTheFallbackWritesTheChangeAndEachExcerptAsADiff(t *testing.T) {
	d, err := build(t, input{Title: "Review", Excerpts: []excerpt{
		{Path: "internal/executor/idle.go", Lines: []int{41, 44}, Note: "  The deadline moves.  "},
		{Path: "internal/executor/idle.go", Lines: []int{44, 94}},
	}})

	require.NoError(t, err)
	assert.Equal(t, "Review", d.Title)
	assert.Equal(t, "plusminus", d.Symbol)
	assert.Equal(t, "5 files changed, +56 -5\n"+
		"\n"+
		"internal/executor/idle.go, +4 -2\n"+
		"-\tdeadline := s.CreatedAt.Add(cacheTTL)\n"+
		"+\tdeadline := s.LastTurnEndedAt.Add(cacheTTL - margin)\n"+
		"+\tif !s.Compactable {\n"+
		"+\t\treturn\n"+
		"+\t}\n"+
		"The deadline moves.\n"+
		"\n"+
		"internal/executor/idle.go, +4 -2\n"+
		"+\t}\n"+
		" \tw.timers[s.ID] = time.AfterFunc(time.Until(deadline), w.fire)\n"+
		" }\n"+
		" \n"+
		"...\n"+
		" \tfor id, t := range w.timers {\n"+
		" \t\tt.Stop()", d.Fallback)
}

func TestTheFallbackOfOneFileSaysFile(t *testing.T) {
	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{Changes: []card.FileChange{session}},
		input{Title: "Review", Excerpts: []excerpt{{Path: "apps/runner/src/compact.ts"}}})

	require.NoError(t, err)
	assert.True(t, strings.HasPrefix(d.Fallback, "1 file changed, +2 -0\n"), d.Fallback)
}

// cutSite is a worksite whose list of changes git cut after listed files, the file of excerpts past
// them: Diff gives it only when it is asked by its path.
type cutSite struct {
	kindtest.FakeSite
	listed int
	asked  [][]string
}

func (s *cutSite) Diff(ctx context.Context, paths ...string) (card.Changes, error) {
	s.asked = append(s.asked, paths)
	changes, err := s.FakeSite.Diff(ctx, paths...)
	if len(paths) == 0 && s.listed < len(changes.Files) {
		changes.Files, changes.Truncated = changes.Files[:s.listed], true
	}
	return changes, err
}

func TestACutListIsToldAndTheFilesPastItAreReadByTheirPath(t *testing.T) {
	s := &cutSite{listed: 3}
	for i := range s.listed {
		s.Changes = append(s.Changes, card.FileChange{Path: fmt.Sprintf("gen/%03d.go", i), Status: "added", Added: 1})
	}
	s.Changes = append(s.Changes, idle)

	d, err := kind{}.Build(t.Context(), s, input{Title: "Review", Excerpts: []excerpt{{Path: idle.Path, Lines: []int{41, 41}}}})

	require.NoError(t, err)
	b := d.Body.Diff
	assert.True(t, b.GetTruncated())
	assert.Equal(t, int32(3), b.GetChangedFiles())
	assert.Equal(t, "r41 a41", shape(b.GetExcerpts()[0]))
	assert.Equal(t, [][]string{nil, {idle.Path}}, s.asked)
	assert.True(t, strings.HasPrefix(d.Fallback, "The change holds more files than git lists: 3 files listed, +3 -0 in them\n"),
		d.Fallback)
}

func TestTheWorksiteSaysWhenItsListIsCut(t *testing.T) {
	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{Changes: []card.FileChange{idle}, Truncated: true},
		input{Title: "Review", Excerpts: []excerpt{{Path: idle.Path, Lines: []int{41, 41}}}})

	require.NoError(t, err)
	assert.True(t, d.Body.Diff.GetTruncated())
	assert.True(t, strings.HasPrefix(d.Fallback, "The change holds more files than git lists: 1 file listed, "), d.Fallback)
}

func TestAListNotCutIsReadOnce(t *testing.T) {
	s := &cutSite{FakeSite: kindtest.FakeSite{Changes: []card.FileChange{idle}}, listed: 500}

	_, err := kind{}.Build(t.Context(), s, input{Title: "Review", Excerpts: []excerpt{{Path: "README.md"}}})

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), `the file "README.md" has no change`)
	assert.Len(t, s.asked, 1)
}

// failingSite is a worksite git cannot read.
type failingSite struct {
	kindtest.FakeSite
}

var errNotARepo = errors.New("NOT_A_REPOSITORY")

func (*failingSite) Diff(context.Context, ...string) (card.Changes, error) {
	return card.Changes{}, errNotARepo
}

func TestAWorksiteGitCannotReadFailsTheCard(t *testing.T) {
	_, err := kind{}.Build(t.Context(), &failingSite{}, input{Title: "Review", Excerpts: []excerpt{{Path: idle.Path}}})

	require.ErrorIs(t, err, errNotARepo)
	assert.NotErrorIs(t, err, agenttools.ErrInvalidInput)
}

func TestTheExcerptsAreCheckedBeforeGitIsRead(t *testing.T) {
	_, err := kind{}.Build(t.Context(), &failingSite{}, input{Title: "Review", Excerpts: []excerpt{{Path: "../x"}}})

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "excerpt 1:")
}
