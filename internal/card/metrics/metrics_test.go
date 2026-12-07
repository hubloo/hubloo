package metrics

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// tiles returns the JSON of n valid metrics.
func tiles(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = `{"label":"Tests","value":1284}`
	}
	return "[" + strings.Join(items, ",") + "]"
}

// withMetric returns the JSON of a card holding the metric given, then a valid one.
func withMetric(metric string) json.RawMessage {
	return json.RawMessage(`{"title":"Build","metrics":[` + metric + `,{"label":"Tests","value":1284}]}`)
}

// build returns the draft of in, failing t on an error.
func build(t *testing.T, in input) card.Draft {
	t.Helper()
	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)
	require.NoError(t, err)
	return d
}

// pair returns an input titled Build holding the metric m, then a count of tests.
func pair(m metric) input {
	return input{Title: "Build", Metrics: []metric{m, {Label: "Tests", Value: "1284"}}}
}

func TestTheMetricsKeepTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"After the optimization","baseline":"main","metrics":[` +
			`{"label":"Build time","value":48,"unit":"s","delta":-9,"better":"lower","history":[61,59,60,57,48]},` +
			`{"label":"Tests","value":1284,"delta":12,"better":"higher","history":[1248,1263,1284]},` +
			`{"label":"Coverage","value":82.4,"unit":"%","delta":1.3,"better":"higher","history":[80.1,81.1,82.4]},` +
			`{"label":"Binary size","value":14.2,"unit":"MB","delta":0.3,"better":"lower","history":[13.9,14.2]}]}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"metrics":` + tiles(2) + `}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","metrics":` + tiles(2) + `}`),
			json.RawMessage(`{"title":"Build","metrics":` + tiles(1) + `}`),
			json.RawMessage(`{"title":"Build","metrics":` + tiles(7) + `}`),
			json.RawMessage(`{"title":"Build","baseline":"` + strings.Repeat("a", 61) + `","metrics":` + tiles(2) + `}`),
			withMetric(`{"value":48}`),
			withMetric(`{"label":"` + strings.Repeat("a", 61) + `","value":48}`),
			withMetric(`{"label":"Build"}`),
			withMetric(`{"label":"Build","value":"fast"}`),
			withMetric(`{"label":"Build","value":1e400}`),
			withMetric(`{"label":"Build","value":1e308}`),
			withMetric(`{"label":"Build","value":-1e16}`),
			withMetric(`{"label":"Build","value":48,"delta":1e308}`),
			json.RawMessage(`{"title":"Build","metrics":[{"label":"a","value":1,"history":[1,1e308]},` +
				`{"label":"b","value":1,"history":[1,1]}]}`),
			withMetric(`{"label":"Build","value":48,"unit":"` + strings.Repeat("a", 13) + `"}`),
			withMetric(`{"label":"Build","value":48,"delta":"less"}`),
			withMetric(`{"label":"Build","value":48,"delta":-1e400}`),
			withMetric(`{"label":"Build","value":48,"delta":-9,"better":"down"}`),
			withMetric(`{"label":"Build","value":48,"history":[48]}`),
			withMetric(`{"label":"Build","value":48,"history":[` + strings.Repeat("1,", 30) + `1]}`),
			withMetric(`{"label":"Build","value":48,"history":["a","b"]}`),
			withMetric(`{"label":"Build","value":48,"history":[61,48]}`),
			withMetric(`{"label":"Build","value":48,"tone":"good"}`),
			json.RawMessage(`{"title":"Build","metrics":` + tiles(2) + `,"color":"red"}`),
		},
		Body: func(d card.Draft) bool { return d.Body.Metrics != nil && len(d.Body.Metrics.GetTiles()) == 4 },
	})
}

func TestTheFallbackListsTheFiguresAndWhatTheyCompareWith(t *testing.T) {
	in := input{Title: "After the optimization", Baseline: " main ", Metrics: []metric{
		{Label: "Build time", Value: "48", Unit: "s", Delta: "-9", Better: "lower"},
		{Label: "Coverage", Value: "82.4", Unit: "%", Delta: "1.3"},
		{Label: "Tests", Value: "1284"},
	}}

	d := build(t, in)

	assert.Equal(t, "After the optimization", d.Title)
	assert.Equal(t, "Build time: 48 s (-9 s vs main)\nCoverage: 82.4 % (+1.3 % vs main)\nTests: 1284", d.Fallback)
	assert.Equal(t, "gauge.with.dots.needle.33percent", d.Symbol)
	assert.Equal(t, "main", d.Body.Metrics.GetBaseline())
}

func TestTheFallbackWritesADeltaWithoutABaseline(t *testing.T) {
	d := build(t, pair(metric{Label: "Build time", Value: "48", Unit: "s", Delta: "0"}))

	assert.Equal(t, "Build time: 48 s (0 s)\nTests: 1284", d.Fallback)
}

func TestATileKeepsWhatTheAgentWrote(t *testing.T) {
	in := pair(metric{
		Label: " Build time ", Value: "48", Unit: " s ", Delta: "-9", Better: "lower", History: []float64{61, 59, 48},
	})
	in.Metrics[1].History = []float64{1270, 1284}

	d := build(t, in)

	tile := d.Body.Metrics.GetTiles()[0]
	assert.Equal(t, "Build time", tile.GetLabel())
	assert.InDelta(t, 48.0, tile.GetValue(), 0)
	assert.Equal(t, "s", tile.GetUnit())
	require.NotNil(t, tile.Delta)
	assert.InDelta(t, -9.0, tile.GetDelta(), 0)
	assert.Equal(t, hubloov1.MetricsBetter_METRICS_BETTER_LOWER, tile.GetBetter())
	assert.Equal(t, []float64{61, 59, 48}, tile.GetHistory())
}

func TestATileWithoutDeltaIsNotCompared(t *testing.T) {
	d := build(t, pair(metric{Label: "Tests", Value: "1284"}))

	tile := d.Body.Metrics.GetTiles()[0]
	assert.Nil(t, tile.Delta)
	assert.Equal(t, hubloov1.MetricsBetter_METRICS_BETTER_UNSPECIFIED, tile.GetBetter())
	assert.Empty(t, tile.GetHistory())
}

func TestAZeroDeltaIsStillACompare(t *testing.T) {
	d := build(t, pair(metric{Label: "Build time", Value: "48", Delta: "0"}))

	tile := d.Body.Metrics.GetTiles()[0]
	require.NotNil(t, tile.Delta)
	assert.Zero(t, tile.GetDelta())
}

func TestBetterIsStoredAsNamed(t *testing.T) {
	for name, want := range map[string]hubloov1.MetricsBetter{
		"":       hubloov1.MetricsBetter_METRICS_BETTER_UNSPECIFIED,
		"higher": hubloov1.MetricsBetter_METRICS_BETTER_HIGHER,
		"lower":  hubloov1.MetricsBetter_METRICS_BETTER_LOWER,
	} {
		t.Run(name, func(t *testing.T) {
			d := build(t, pair(metric{Label: "Build time", Value: "48", Delta: "-9", Better: name}))

			assert.Equal(t, want, d.Body.Metrics.GetTiles()[0].GetBetter())
		})
	}
}

func TestATileIsWrittenWithTheDecimalsOfItsValueAndItsDelta(t *testing.T) {
	for _, c := range []struct {
		value, delta json.Number
		want         int32
	}{
		{"48", "", 0},
		{"82.40", "", 2},
		{"82.4", "1.25", 2},
		{"48", "-9.5", 1},
		{"1e3", "", 0},
		{"1.5E-3", "", 4},
		{"2.5e+1", "", 0},
		{"1e-9", "", MaxDecimals},
		{"3.14159265", "", MaxDecimals},
		{"0e99999999999999999999", "", 0},
		{"1e-99999999999999999999", "", MaxDecimals},
	} {
		t.Run(string(c.value)+" "+string(c.delta), func(t *testing.T) {
			d := build(t, pair(metric{Label: "Figure", Value: c.value, Delta: c.delta}))

			assert.Equal(t, c.want, d.Body.Metrics.GetTiles()[0].GetDecimals())
		})
	}
}

func TestTheFallbackWritesTheDecimalsOfTheTile(t *testing.T) {
	d := build(t, pair(metric{Label: "Coverage", Value: "82.40", Unit: "%", Delta: "1"}))

	assert.Equal(t, "Coverage: 82.40 % (+1.00 %)\nTests: 1284", d.Fallback)
}

func TestTheErrorNamesTheMetricItRefuses(t *testing.T) {
	in := input{Title: "Build", Metrics: []metric{{Label: "Tests", Value: "1"}, {Label: "Build", Value: "48", Better: "up"}}}

	_, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.Error(t, err)
	assert.Contains(t, err.Error(), "metric 2")
}

func TestAHistoryGoesToEveryMetricOrToNone(t *testing.T) {
	in := pair(metric{Label: "Build time", Value: "48", History: []float64{61, 48}})

	_, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "not to 1 of 2")
}

func TestAFigureUpToTheLargestMagnitudeIsKept(t *testing.T) {
	d := build(t, pair(metric{Label: "Bytes", Value: "1e15", Delta: "-1e15"}))

	tile := d.Body.Metrics.GetTiles()[0]
	assert.InDelta(t, MaxMagnitude, tile.GetValue(), 0)
	assert.InDelta(t, -MaxMagnitude, tile.GetDelta(), 0)
}
