// Package metrics is the card of the tool show_metrics: a few figures side by side, each a tile
// with its unit, how much it changed and whether that is good news, and its recent history.
package metrics

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"strconv"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool show_metrics in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-metrics", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the card holds.
	MaxTitleLength = 120
	// MaxBaselineLength is the most characters the baseline holds.
	MaxBaselineLength = 60
	// MinTiles is the fewest figures a card holds: a single figure reads better in prose.
	MinTiles = 2
	// MaxTiles is the most figures a card holds.
	MaxTiles = 6
	// MaxLabelLength is the most characters the label of a figure holds.
	MaxLabelLength = 60
	// MaxUnitLength is the most characters the unit of a figure holds.
	MaxUnitLength = 12
	// MinHistory is the fewest values a history holds, the fewest a line is drawn through.
	MinHistory = 2
	// MaxHistory is the most values a history holds.
	MaxHistory = 30
	// MaxDecimals is the most digits after the decimal point a figure is written with.
	MaxDecimals = 6
	// MaxMagnitude is the largest size of a number of a card: past it the app could not scale or
	// write it.
	MaxMagnitude = 1e15
)

// betters are the words the agent says which way of a figure is better with.
var betters = map[string]hubloov1.MetricsBetter{
	"higher": hubloov1.MetricsBetter_METRICS_BETTER_HIGHER,
	"lower":  hubloov1.MetricsBetter_METRICS_BETTER_LOWER,
}

// New returns the tool show_metrics, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives show_metrics.
type input struct {
	Title    string   `json:"title"`
	Baseline string   `json:"baseline"`
	Metrics  []metric `json:"metrics"`
}

// metric is one figure of the input, as the agent writes it. Its numbers are kept as written, so
// that the card writes them with the decimals the agent gave.
type metric struct {
	Label   string      `json:"label"`
	Value   json.Number `json:"value"`
	Unit    string      `json:"unit"`
	Delta   json.Number `json:"delta"`
	Better  string      `json:"better"`
	History []float64   `json:"history"`
}

// kind is the Kind of the cards of show_metrics.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "show_metrics",
		Description: "Shows a card of 2 to 6 key figures side by side, each a tile with its value, its unit, " +
			"how much it changed and whether that is good news, and their recent history as small lines. " +
			"Use it for a before and after (an optimization, a refactor), the results of a test or " +
			"benchmark run, or the health of a build, rather than numbers in prose.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the figures are about, a few words.","minLength":1,"maxLength":120},` +
			`"baseline":{"type":"string","description":"What the deltas compare with, a few words such as main or last week; omit it when it goes without saying.","maxLength":60},` +
			`"metrics":{"type":"array","description":"The figures, in the order to show them.","minItems":2,"maxItems":6,` +
			`"items":{"type":"object","properties":{` +
			`"label":{"type":"string","description":"What the figure measures, a few words.","minLength":1,"maxLength":60},` +
			`"value":{"type":"number","description":"The figure, with the decimals it should be written with."},` +
			`"unit":{"type":"string","description":"The unit of the figure and of its delta, such as s, ms, % or MB; omit it for a count.","maxLength":12},` +
			`"delta":{"type":"number","description":"How much the figure changed since the baseline, in its unit (points for a %), negative when it went down; omit it when it is not compared."},` +
			`"better":{"type":"string","enum":["higher","lower"],"description":"Which way of the figure is good news, which colors its delta; omit it when neither is."},` +
			`"history":{"type":"array","description":"The figure over time, oldest first, ending with the value, drawn as a small line; give one to every metric or to none.","minItems":2,"maxItems":30,"items":{"type":"number"}}},` +
			`"required":["label","value"],"additionalProperties":false}}},` +
			`"required":["title","metrics"],"additionalProperties":false}`),
	}
}

func (kind) Build(_ context.Context, _ card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	baseline := strings.TrimSpace(in.Baseline)
	if !text.Fits(baseline, MaxBaselineLength) {
		return card.Draft{}, card.Invalid("the baseline has more than %d characters", MaxBaselineLength)
	}
	if len(in.Metrics) < MinTiles || len(in.Metrics) > MaxTiles {
		return card.Draft{}, card.Invalid("the card needs %d to %d metrics, not %d", MinTiles, MaxTiles, len(in.Metrics))
	}
	body := &hubloov1.MetricsCard{Baseline: baseline}
	lines := make([]string, 0, len(in.Metrics))
	histories := 0
	for i, m := range in.Metrics {
		tile, err := buildTile(m)
		if err != nil {
			return card.Draft{}, fmt.Errorf("metric %d: %w", i+1, err)
		}
		body.Tiles = append(body.Tiles, tile)
		lines = append(lines, fallbackLine(tile, baseline))
		if len(tile.GetHistory()) > 0 {
			histories++
		}
	}
	// The tiles of a card read side by side: a line under some of them alone would read as missing
	// under the others.
	if histories > 0 && histories < len(body.Tiles) {
		return card.Draft{}, card.Invalid(
			"give a history to every metric or to none, not to %d of %d", histories, len(body.Tiles))
	}
	return card.Draft{
		Title:    title,
		Fallback: strings.Join(lines, "\n"),
		Symbol:   "gauge.with.dots.needle.33percent",
		Body:     card.Body{Metrics: body},
	}, nil
}

// buildTile checks m and makes its tile.
func buildTile(m metric) (*hubloov1.MetricsTile, error) {
	label, err := card.Required("label", m.Label, MaxLabelLength)
	if err != nil {
		return nil, err
	}
	if m.Value == "" {
		return nil, card.Invalid("the value is missing")
	}
	value, err := parseNumber("value", m.Value)
	if err != nil {
		return nil, err
	}
	unit := strings.TrimSpace(m.Unit)
	if !text.Fits(unit, MaxUnitLength) {
		return nil, card.Invalid("the unit has more than %d characters", MaxUnitLength)
	}
	better, ok := betters[m.Better]
	if !ok && m.Better != "" {
		return nil, card.Invalid("better %q is neither higher nor lower", m.Better)
	}
	if len(m.History) > 0 && (len(m.History) < MinHistory || len(m.History) > MaxHistory) {
		return nil, card.Invalid("a history holds %d to %d values, not %d", MinHistory, MaxHistory, len(m.History))
	}
	for _, v := range m.History {
		if !fits(v) {
			return nil, card.Invalid("a value of the history is larger than %g", MaxMagnitude)
		}
	}
	tile := &hubloov1.MetricsTile{
		Label:    label,
		Value:    value,
		Unit:     unit,
		Decimals: decimals(m.Value),
		Better:   better,
		History:  m.History,
	}
	if m.Delta != "" {
		delta, err := parseNumber("delta", m.Delta)
		if err != nil {
			return nil, err
		}
		tile.Delta = &delta
		tile.Decimals = max(tile.Decimals, decimals(m.Delta))
	}
	return tile, nil
}

// parseNumber returns the number n names, refusing one too large for the card to hold.
func parseNumber(field string, n json.Number) (float64, error) {
	f, err := strconv.ParseFloat(string(n), 64)
	if err != nil || !fits(f) {
		return 0, card.Invalid("the %s %s is not a number the card can hold, at most %g", field, n, MaxMagnitude)
	}
	return f, nil
}

// fits tells whether f is a finite number no larger than MaxMagnitude.
func fits(f float64) bool {
	return !math.IsNaN(f) && math.Abs(f) <= MaxMagnitude
}

// decimals is how many digits after the decimal point n is written with, MaxDecimals at most: 2
// for 82.40, none for 48 or 1e3.
func decimals(n json.Number) int32 {
	mantissa, exponent, _ := strings.Cut(strings.ToLower(string(n)), "e")
	_, fraction, _ := strings.Cut(mantissa, ".")
	digits := len(fraction)
	if exponent != "" {
		e, err := strconv.Atoi(exponent)
		switch {
		case err != nil && strings.HasPrefix(exponent, "-"):
			// An exponent past the range of an int moves the point past any digit the card writes.
			return MaxDecimals
		case err != nil:
			return 0
		}
		digits -= max(e, -MaxDecimals)
	}
	switch {
	case digits < 0:
		return 0
	case digits > MaxDecimals:
		return MaxDecimals
	}
	return int32(digits)
}

// fallbackLine is the line of the fallback text of t: its label, its value and its delta, with what
// the delta compares with.
func fallbackLine(t *hubloov1.MetricsTile, baseline string) string {
	line := t.GetLabel() + ": " + withUnit(strconv.FormatFloat(t.GetValue(), 'f', int(t.GetDecimals()), 64), t.GetUnit())
	if t.Delta == nil {
		return line
	}
	delta := strconv.FormatFloat(t.GetDelta(), 'f', int(t.GetDecimals()), 64)
	if t.GetDelta() > 0 {
		delta = "+" + delta
	}
	delta = withUnit(delta, t.GetUnit())
	if baseline != "" {
		delta += " vs " + baseline
	}
	return line + " (" + delta + ")"
}

// withUnit is number followed by unit, if any.
func withUnit(number, unit string) string {
	if unit == "" {
		return number
	}
	return number + " " + unit
}
