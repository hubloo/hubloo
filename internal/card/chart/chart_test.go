package chart

import (
	"encoding/json"
	"fmt"
	"math"
	"strconv"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// labels returns the JSON of n labels.
func labels(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = fmt.Sprintf(`"p%d"`, i)
	}
	return "[" + strings.Join(items, ",") + "]"
}

// values returns the JSON of n values.
func values(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = strconv.Itoa(i)
	}
	return "[" + strings.Join(items, ",") + "]"
}

// withSeries returns the JSON of a line chart over two labels holding the series given.
func withSeries(series ...string) json.RawMessage {
	return json.RawMessage(`{"title":"Cold start","labels":["a41","a42"],"series":[` + strings.Join(series, ",") + `]}`)
}

// number returns a pointer to v, as a value of the input.
func number(v float64) *float64 { return &v }

func TestTheChartKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"Cold start","kind":"line","unit":"ms","labels":["a41","a42","a43"],` +
			`"series":[{"name":"main","values":[412,410,418]},{"name":"branch","values":[405,366,341.5]}]}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"labels":["a","b"],"series":[{"values":[1,2]}]}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","labels":["a","b"],"series":[{"values":[1,2]}]}`),
			json.RawMessage(`{"title":"x","kind":"pie","labels":["a","b"],"series":[{"values":[1,2]}]}`),
			json.RawMessage(`{"title":"x","unit":"` + strings.Repeat("u", 17) + `","labels":["a","b"],"series":[{"values":[1,2]}]}`),
			json.RawMessage(`{"title":"x","labels":["a"],"series":[{"values":[1]}]}`),
			json.RawMessage(`{"title":"x","labels":` + labels(101) + `,"series":[{"values":` + values(101) + `}]}`),
			json.RawMessage(`{"title":"x","labels":["a"," "],"series":[{"values":[1,2]}]}`),
			json.RawMessage(`{"title":"x","labels":["a","` + strings.Repeat("l", 41) + `"],"series":[{"values":[1,2]}]}`),
			json.RawMessage(`{"title":"x","labels":["a","b"],"series":[]}`),
			withSeries(
				`{"name":"a","values":[1,2]}`, `{"name":"b","values":[1,2]}`, `{"name":"c","values":[1,2]}`,
				`{"name":"d","values":[1,2]}`, `{"name":"e","values":[1,2]}`),
			withSeries(`{"name":"main","values":[1,2]}`, `{"values":[1,2]}`),
			withSeries(`{"name":"` + strings.Repeat("n", 41) + `","values":[1,2]}`),
			withSeries(`{"name":"main","values":[1,2]}`, `{"name":" main ","values":[3,4]}`),
			withSeries(`{"values":[1]}`),
			withSeries(`{"values":[1,2,3]}`),
			withSeries(`{"values":[1,null]}`),
			withSeries(`{"values":[1,2e15]}`),
			withSeries(`{"values":[1,"2"]}`),
			json.RawMessage(`{"title":"x","kind":"bar","labels":` + labels(31) + `,"series":[` +
				`{"name":"a","values":` + values(31) + `},{"name":"b","values":` + values(31) + `}]}`),
			json.RawMessage(`{"title":"x","labels":["a","b"],"series":[{"values":[1,2]}],"color":"red"}`),
		},
		Body: func(d card.Draft) bool {
			c := d.Body.Chart
			return c != nil && len(c.GetLabels()) == 3 && len(c.GetSeries()) == 2
		},
	})
}

func TestChartFallbackListsTheValuesOfEachLabel(t *testing.T) {
	in := input{Title: "Cold start", Unit: "ms", Labels: []string{"a41", "a42"}, Series: []series{
		{Name: "main", Values: []*float64{number(412), number(410)}},
		{Name: "branch", Values: []*float64{number(405), number(341.5)}},
	}}

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Equal(t, "Cold start", d.Title)
	assert.Equal(t, "a41: main 412 ms, branch 405 ms\na42: main 410 ms, branch 341.5 ms", d.Fallback)
	assert.Equal(t, "chart.xyaxis.line", d.Symbol)
}

func TestTheFallbackOfOneUnnamedSeriesWithoutUnitIsItsValues(t *testing.T) {
	in := input{Title: "Errors", Labels: []string{"14:00", "14:05"}, Series: []series{
		{Values: []*float64{number(0), number(-3.25)}},
	}}

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Equal(t, "14:00: 0\n14:05: -3.25", d.Fallback)
}

func TestAChartWithoutKindIsALineChart(t *testing.T) {
	in := input{Title: "x", Labels: []string{"a", "b"}, Series: []series{{Values: []*float64{number(1), number(2)}}}}

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Equal(t, hubloov1.ChartKind_CHART_KIND_LINE, d.Body.Chart.GetKind())
}

func TestABarChartTakesASingleLabel(t *testing.T) {
	in := input{Title: "x", Kind: "bar", Labels: []string{"a"}, Series: []series{{Values: []*float64{number(1)}}}}

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Equal(t, hubloov1.ChartKind_CHART_KIND_BAR, d.Body.Chart.GetKind())
	assert.Equal(t, []string{"a"}, d.Body.Chart.GetLabels())
}

func TestABarChartHoldsAsManyBarsAsItsCap(t *testing.T) {
	points := MaxBars / MaxSeries
	in := input{Title: "x", Kind: "bar", Labels: make([]string, points)}
	for i := range in.Labels {
		in.Labels[i] = strconv.Itoa(i)
	}
	for i := range MaxSeries {
		s := series{Name: "s" + strconv.Itoa(i), Values: make([]*float64, points)}
		for j := range s.Values {
			s.Values[j] = number(float64(j))
		}
		in.Series = append(in.Series, s)
	}

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Len(t, d.Body.Chart.GetSeries(), MaxSeries)
}

func TestTheTextsOfAChartAreStoredTrimmed(t *testing.T) {
	in := input{Title: " Cold start ", Unit: " ms ", Labels: []string{" a41 ", "a42"}, Series: []series{
		{Name: " main ", Values: []*float64{number(1), number(MaxMagnitude)}},
		{Name: "branch", Values: []*float64{number(-MaxMagnitude), number(2)}},
	}}

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	c := d.Body.Chart
	assert.Equal(t, "Cold start", d.Title)
	assert.Equal(t, "ms", c.GetUnit())
	assert.Equal(t, []string{"a41", "a42"}, c.GetLabels())
	assert.Equal(t, "main", c.GetSeries()[0].GetName())
	assert.Equal(t, []float64{1, MaxMagnitude}, c.GetSeries()[0].GetValues())
	assert.Equal(t, []float64{-MaxMagnitude, 2}, c.GetSeries()[1].GetValues())
}

func TestAnErrorNamesTheSeriesAndTheValueTheAgentFixes(t *testing.T) {
	in := input{Title: "x", Labels: []string{"a", "b"}, Series: []series{
		{Name: "main", Values: []*float64{number(1), number(2)}},
		{Name: "branch", Values: []*float64{number(1), nil}},
	}}

	_, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.Error(t, err)
	assert.Contains(t, err.Error(), "series 2")
	assert.Contains(t, err.Error(), "value 2 is null")
}

func TestAChartRefusesAValueThatIsNotFiniteOrTooLarge(t *testing.T) {
	cases := map[string]struct {
		value  float64
		reason string
	}{
		"nan":           {math.NaN(), "value 2 is not a finite number"},
		"infinity":      {math.Inf(1), "value 2 is not a finite number"},
		"minus inf":     {math.Inf(-1), "value 2 is not a finite number"},
		"too large":     {1e308, "value 2 is past 1e+15"},
		"too far below": {-1e308, "value 2 is past 1e+15"},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			in := input{Title: "x", Labels: []string{"a", "b"}, Series: []series{
				{Values: []*float64{number(1), number(tc.value)}},
			}}

			_, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
			assert.Contains(t, err.Error(), tc.reason)
		})
	}
}
