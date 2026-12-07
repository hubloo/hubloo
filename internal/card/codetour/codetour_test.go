package codetour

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
)

// numbered returns a file of n lines, each naming its number.
func numbered(n int) []byte {
	var b strings.Builder
	for i := 1; i <= n; i++ {
		fmt.Fprintf(&b, "line %d\n", i)
	}
	return []byte(b.String())
}

// site returns a worksite holding a Go file of 40 lines and a few odd files.
func site() *kindtest.FakeSite {
	return &kindtest.FakeSite{Files: map[string][]byte{
		"internal/tool.go": numbered(40),
		"short.go":         []byte("package short\n"),
		"empty.go":         {},
		"blob.bin":         {0x50, 0x00, 0x4b},
		"latin1.txt":       {0x63, 0x61, 0x66, 0xe9},
		"big.txt":          make([]byte, card.MaxReadBytes+1),
	}}
}

// withStep returns the JSON of a tour holding the one step given.
func withStep(step string) json.RawMessage {
	return json.RawMessage(`{"title":"How a tool is called","steps":[` + step + `]}`)
}

// steps returns the JSON of n valid steps.
func steps(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = fmt.Sprintf(`{"title":"Step %d","path":"internal/tool.go","start_line":%d,"note":"x"}`, i, i+1)
	}
	return "[" + strings.Join(items, ",") + "]"
}

func TestTheCodeTourKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"How a tool is called","steps":[` +
			`{"title":"The registry finds the tool","path":"internal/tool.go","start_line":18,"end_line":25,` +
			`"note":"The service looks the tool up by its name."},` +
			`{"title":"The package is named","path":"short.go","start_line":1,"note":"One line."}]}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"steps":` + steps(1) + `}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","steps":` + steps(1) + `}`),
			json.RawMessage(`{"title":"Tour","steps":[]}`),
			json.RawMessage(`{"title":"Tour","steps":` + steps(13) + `}`),
			withStep(`{"path":"internal/tool.go","start_line":1,"note":"x"}`),
			withStep(`{"title":"` + strings.Repeat("a", 121) + `","path":"internal/tool.go","start_line":1,"note":"x"}`),
			withStep(`{"title":"x","start_line":1,"note":"x"}`),
			withStep(`{"title":"x","path":"internal/tool.go","start_line":1}`),
			withStep(`{"title":"x","path":"internal/tool.go","start_line":1,"note":"` + strings.Repeat("a", 1001) + `"}`),
			withStep(`{"title":"x","path":"internal/tool.go","note":"x"}`),
			withStep(`{"title":"x","path":"internal/tool.go","start_line":-2,"note":"x"}`),
			withStep(`{"title":"x","path":"internal/tool.go","start_line":5,"end_line":4,"note":"x"}`),
			withStep(`{"title":"x","path":"internal/tool.go","start_line":1,"end_line":31,"note":"x"}`),
			withStep(`{"title":"x","path":"internal/tool.go","start_line":1.5,"note":"x"}`),
			withStep(`{"title":"x","path":"internal/tool.go","start_line":41,"note":"x"}`),
			withStep(`{"title":"x","path":"internal/tool.go","start_line":39,"end_line":41,"note":"x"}`),
			withStep(`{"title":"x","path":"empty.go","start_line":1,"note":"x"}`),
			withStep(`{"title":"x","path":"missing.go","start_line":1,"note":"x"}`),
			withStep(`{"title":"x","path":"../outside.go","start_line":1,"note":"x"}`),
			withStep(`{"title":"x","path":"/etc/hosts","start_line":1,"note":"x"}`),
			withStep(`{"title":"x","path":"blob.bin","start_line":1,"note":"x"}`),
			withStep(`{"title":"x","path":"latin1.txt","start_line":1,"note":"x"}`),
			withStep(`{"title":"x","path":"big.txt","start_line":1,"note":"x"}`),
			withStep(`{"title":"x","path":"short.go","start_line":1,"note":"x","lines":["forged"]}`),
		},
		Body: func(d card.Draft) bool { return d.Body.CodeTour != nil && len(d.Body.CodeTour.GetSteps()) == 2 },
		Site: site(),
	})
}

func TestNewNamesTheToolCodeTour(t *testing.T) {
	tool := New(nil)

	assert.Equal(t, "code_tour", tool.Name())
}

func TestAStepShowsItsLinesAndAFewAroundThem(t *testing.T) {
	in := input{Title: "Tour", Steps: []step{
		{Title: "Call", Path: "internal/tool.go", StartLine: 18, EndLine: 20, Note: "  It calls the tool.  "},
	}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	s := d.Body.CodeTour.GetSteps()[0]
	assert.Equal(t, "Call", s.GetTitle())
	assert.Equal(t, "internal/tool.go", s.GetPath())
	assert.Equal(t, int32(18), s.GetStartLine())
	assert.Equal(t, int32(20), s.GetEndLine())
	assert.Equal(t, "It calls the tool.", s.GetNote())
	assert.Equal(t, int32(16), s.GetFirstLine())
	assert.Equal(t, []string{"line 16", "line 17", "line 18", "line 19", "line 20", "line 21", "line 22"}, s.GetLines())
}

func TestTheLinesAroundAStepStopAtTheEdgesOfTheFile(t *testing.T) {
	in := input{Title: "Tour", Steps: []step{
		{Title: "Top", Path: "internal/tool.go", StartLine: 1, EndLine: 2, Note: "x"},
		{Title: "Bottom", Path: "internal/tool.go", StartLine: 40, Note: "x"},
	}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	top, bottom := d.Body.CodeTour.GetSteps()[0], d.Body.CodeTour.GetSteps()[1]
	assert.Equal(t, int32(1), top.GetFirstLine())
	assert.Equal(t, []string{"line 1", "line 2", "line 3", "line 4"}, top.GetLines())
	assert.Equal(t, int32(38), bottom.GetFirstLine())
	assert.Equal(t, []string{"line 38", "line 39", "line 40"}, bottom.GetLines())
}

func TestAStepWithoutEndPointsAtItsStartLine(t *testing.T) {
	in := input{Title: "Tour", Steps: []step{{Title: "Package", Path: "short.go", StartLine: 1, Note: "x"}}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	s := d.Body.CodeTour.GetSteps()[0]
	assert.Equal(t, int32(1), s.GetEndLine())
	assert.Equal(t, []string{"package short"}, s.GetLines())
}

func TestTheFallbackListsTheStepsWhereTheyPoint(t *testing.T) {
	in := input{Title: " How a tool is called ", Steps: []step{
		{Title: "The registry finds the tool", Path: "internal/tool.go", StartLine: 18, EndLine: 25, Note: "By name."},
		{Title: "The package", Path: "short.go", StartLine: 1, Note: "One line."},
	}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	assert.Equal(t, "How a tool is called", d.Title)
	assert.Equal(t, "1. The registry finds the tool (internal/tool.go:18-25)\nBy name.\n"+
		"2. The package (short.go:1)\nOne line.", d.Fallback)
	assert.Equal(t, "map", d.Symbol)
	assert.Empty(t, d.Key)
}

func TestThePathOfAStepIsStoredClean(t *testing.T) {
	in := input{Title: "Tour", Steps: []step{{Title: "x", Path: " ./internal//tool.go ", StartLine: 3, Note: "x"}}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	assert.Equal(t, "internal/tool.go", d.Body.CodeTour.GetSteps()[0].GetPath())
}

func TestALongLineIsCutWithAnEllipsis(t *testing.T) {
	long := strings.Repeat("é", MaxLineLength+50)
	fits := strings.Repeat("a", MaxLineLength)
	s := &kindtest.FakeSite{Files: map[string][]byte{"min.js": []byte(long + "\n" + fits + "\n")}}
	in := input{Title: "Tour", Steps: []step{{Title: "x", Path: "min.js", StartLine: 1, EndLine: 2, Note: "x"}}}

	d, err := kind{}.Build(t.Context(), s, in)

	require.NoError(t, err)
	lines := d.Body.CodeTour.GetSteps()[0].GetLines()
	assert.Equal(t, strings.Repeat("é", MaxLineLength-1)+"…", lines[0])
	assert.Equal(t, fits, lines[1])
}

func TestTheLinesLoseTheCarriageReturnsOfTheirEnds(t *testing.T) {
	s := &kindtest.FakeSite{Files: map[string][]byte{"win.txt": []byte("one\r\ntwo\r\n\r\nfour")}}
	in := input{Title: "Tour", Steps: []step{{Title: "x", Path: "win.txt", StartLine: 1, EndLine: 4, Note: "x"}}}

	d, err := kind{}.Build(t.Context(), s, in)

	require.NoError(t, err)
	assert.Equal(t, []string{"one", "two", "", "four"}, d.Body.CodeTour.GetSteps()[0].GetLines())
}

// countingSite is a site that counts the reads of each path.
type countingSite struct {
	*kindtest.FakeSite
	reads map[string]int
}

func (s *countingSite) Read(ctx context.Context, p string, limit int64) ([]byte, error) {
	s.reads[p]++
	return s.FakeSite.Read(ctx, p, limit)
}

func TestAFileShownByManyStepsIsReadOnce(t *testing.T) {
	s := &countingSite{FakeSite: site(), reads: map[string]int{}}
	in := input{Title: "Tour", Steps: []step{
		{Title: "a", Path: "internal/tool.go", StartLine: 1, Note: "x"},
		{Title: "b", Path: "./internal/tool.go", StartLine: 9, Note: "x"},
		{Title: "c", Path: "short.go", StartLine: 1, Note: "x"},
	}}

	_, err := kind{}.Build(t.Context(), s, in)

	require.NoError(t, err)
	assert.Equal(t, map[string]int{"internal/tool.go": 1, "short.go": 1}, s.reads)
}

func TestTheStepsOfTheSameFileShareNoLines(t *testing.T) {
	in := input{Title: "Tour", Steps: []step{
		{Title: "a", Path: "internal/tool.go", StartLine: 3, Note: "x"},
		{Title: "b", Path: "internal/tool.go", StartLine: 4, Note: "x"},
	}}

	d, err := kind{}.Build(t.Context(), site(), in)
	require.NoError(t, err)
	d.Body.CodeTour.GetSteps()[0].Lines[2] = "changed"

	assert.Equal(t, "line 3", d.Body.CodeTour.GetSteps()[1].GetLines()[1])
}

func TestTheErrorsOfTheSiteNameTheStep(t *testing.T) {
	tests := map[string]struct {
		path string
		want error
	}{
		"Outside":  {"../x.go", card.ErrOutsideSite},
		"TooLarge": {"big.txt", card.ErrAssetTooLarge},
		"Missing":  {"missing.go", agenttools.ErrInvalidInput},
	}
	for name, tt := range tests {
		t.Run(name, func(t *testing.T) {
			in := input{Title: "Tour", Steps: []step{
				{Title: "a", Path: "short.go", StartLine: 1, Note: "x"},
				{Title: "b", Path: tt.path, StartLine: 1, Note: "x"},
			}}

			_, err := kind{}.Build(t.Context(), site(), in)

			require.ErrorIs(t, err, tt.want)
			assert.Contains(t, err.Error(), "step 2")
		})
	}
}

// failingSite is a site whose reads fail as a disk would.
type failingSite struct{ kindtest.FakeSite }

var errDisk = errors.New("the disk failed")

func (failingSite) Read(context.Context, string, int64) ([]byte, error) { return nil, errDisk }

func TestAFailureOfTheSiteIsNotTheFaultOfTheAgent(t *testing.T) {
	in := input{Title: "Tour", Steps: []step{{Title: "a", Path: "short.go", StartLine: 1, Note: "x"}}}

	_, err := kind{}.Build(t.Context(), &failingSite{}, in)

	require.ErrorIs(t, err, errDisk)
	assert.NotErrorIs(t, err, agenttools.ErrInvalidInput)
}

func TestTheSchemaStatesTheLimitsBuildChecks(t *testing.T) {
	type property struct {
		MaxLength   int    `json:"maxLength"`
		Description string `json:"description"`
	}
	var schema struct {
		Properties struct {
			Title property `json:"title"`
			Steps struct {
				MaxItems int `json:"maxItems"`
				Items    struct {
					Properties map[string]property `json:"properties"`
				} `json:"items"`
			} `json:"steps"`
		} `json:"properties"`
	}

	require.NoError(t, json.Unmarshal(kind{}.Tool().InputSchema, &schema))

	assert.Equal(t, MaxTitleLength, schema.Properties.Title.MaxLength)
	assert.Equal(t, MaxSteps, schema.Properties.Steps.MaxItems)
	props := schema.Properties.Steps.Items.Properties
	assert.Equal(t, MaxStepTitleLength, props["title"].MaxLength)
	assert.Equal(t, MaxPathLength, props["path"].MaxLength)
	assert.Equal(t, MaxNoteLength, props["note"].MaxLength)
	assert.Contains(t, props["end_line"].Description, fmt.Sprintf("at most %d lines", MaxStepLines))
}

func TestTheStepsAreStoredInTheirOrder(t *testing.T) {
	in := input{Title: "Tour", Steps: []step{
		{Title: "first", Path: "internal/tool.go", StartLine: 30, Note: "x"},
		{Title: "second", Path: "internal/tool.go", StartLine: 2, Note: "x"},
	}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	titles := make([]string, 0, 2)
	for _, s := range d.Body.CodeTour.GetSteps() {
		titles = append(titles, s.GetTitle())
	}
	assert.Equal(t, []string{"first", "second"}, titles)
}
