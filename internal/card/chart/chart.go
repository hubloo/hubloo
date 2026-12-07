// Package chart is the card of the tool show_chart: up to four series of numbers over the same
// labels, drawn as lines or as bars against one axis.
package chart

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

// Module provides the tool show_chart in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-chart", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the chart holds.
	MaxTitleLength = 120
	// MaxSeries is the most series a chart holds: past four, the colours of the series no longer
	// read apart, whatever the sight of the reader.
	MaxSeries = 4
	// MaxPoints is the most labels a line chart holds.
	MaxPoints = 100
	// MaxBars is the most bars a bar chart draws, its labels times its series: past it, a bar
	// is too thin to point at.
	MaxBars = 60
	// MaxLabelLength is the most characters a label holds.
	MaxLabelLength = 40
	// MaxNameLength is the most characters the name of a series holds.
	MaxNameLength = 40
	// MaxUnitLength is the most characters the unit holds.
	MaxUnitLength = 16
	// MaxMagnitude is the largest value a chart holds, whatever its sign, so that its axis and
	// its figures stay readable.
	MaxMagnitude = 1e15
)

// kinds are the kinds of chart the agent names, by the kind they stand for.
var kinds = map[string]hubloov1.ChartKind{
	"line": hubloov1.ChartKind_CHART_KIND_LINE,
	"bar":  hubloov1.ChartKind_CHART_KIND_BAR,
}

// New returns the tool show_chart, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives show_chart.
type input struct {
	Title  string   `json:"title"`
	Kind   string   `json:"kind"`
	Unit   string   `json:"unit"`
	Labels []string `json:"labels"`
	Series []series `json:"series"`
}

// series is one series of the input, as the agent writes it. A value is a pointer so that a null
// is refused rather than read as zero.
type series struct {
	Name   string     `json:"name"`
	Values []*float64 `json:"values"`
}

// kind is the Kind of the cards of show_chart.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "show_chart",
		Description: "Shows a card with a chart: up to four series of numbers over the same labels, drawn " +
			"as lines or as bars against one axis, each value readable under the pointer. Use it when a " +
			"trend or a comparison of figures reads better drawn than written: timings across commits, " +
			"sizes per package, counts per day. Every value of a chart shares one unit; figures of two " +
			"units go in two charts. Use lines for a value that changes along ordered labels, bars to " +
			"compare amounts.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the chart shows, a few words.","minLength":1,"maxLength":120},` +
			`"kind":{"type":"string","enum":["line","bar"],"description":"Lines through the values, or bars rising from zero; line when omitted."},` +
			`"unit":{"type":"string","description":"The unit every value shares, such as ms, MB or %.","maxLength":16},` +
			`"labels":{"type":"array","description":"The points along the horizontal axis, in order: commits, days, packages. ` +
			`A line chart holds 2 to 100; a bar chart up to 60 bars, labels times series.",` +
			`"minItems":1,"maxItems":100,"items":{"type":"string","minLength":1,"maxLength":40}},` +
			`"series":{"type":"array","description":"The series, 1 to 4, each with one number per label.","minItems":1,"maxItems":4,` +
			`"items":{"type":"object","properties":{` +
			`"name":{"type":"string","description":"What the series measures; required when the chart holds two or more.","maxLength":40},` +
			`"values":{"type":"array","description":"One number per label, in the order of the labels.","items":{"type":"number"}}},` +
			`"required":["values"],"additionalProperties":false}}},` +
			`"required":["title","labels","series"],"additionalProperties":false}`),
	}
}

func (kind) Build(_ context.Context, _ card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	chartKind, err := parseKind(in.Kind)
	if err != nil {
		return card.Draft{}, err
	}
	unit := strings.TrimSpace(in.Unit)
	if !text.Fits(unit, MaxUnitLength) {
		return card.Draft{}, card.Invalid("the unit has more than %d characters", MaxUnitLength)
	}
	labels, err := buildLabels(in.Labels, chartKind)
	if err != nil {
		return card.Draft{}, err
	}
	built, err := buildSeries(in.Series, len(labels), chartKind)
	if err != nil {
		return card.Draft{}, err
	}
	body := &hubloov1.ChartCard{Kind: chartKind, Labels: labels, Series: built, Unit: unit}
	return card.Draft{
		Title:    title,
		Fallback: fallback(body),
		Symbol:   "chart.xyaxis.line",
		Body:     card.Body{Chart: body},
	}, nil
}

// parseKind returns the kind named by s, a line for an empty one.
func parseKind(s string) (hubloov1.ChartKind, error) {
	if s == "" {
		return hubloov1.ChartKind_CHART_KIND_LINE, nil
	}
	k, ok := kinds[s]
	if !ok {
		return 0, card.Invalid("the kind %q is neither line nor bar", s)
	}
	return k, nil
}

// buildLabels checks the labels of a chart of kind k and returns them trimmed.
func buildLabels(labels []string, k hubloov1.ChartKind) ([]string, error) {
	least := 1
	if k == hubloov1.ChartKind_CHART_KIND_LINE {
		least = 2
	}
	if len(labels) < least || len(labels) > MaxPoints {
		return nil, card.Invalid("the chart needs %d to %d labels, not %d", least, MaxPoints, len(labels))
	}
	built := make([]string, 0, len(labels))
	for i, l := range labels {
		label, err := card.Required("label", l, MaxLabelLength)
		if err != nil {
			return nil, fmt.Errorf("label %d: %w", i+1, err)
		}
		built = append(built, label)
	}
	return built, nil
}

// buildSeries checks the series of a chart of kind k over points labels and makes their messages.
func buildSeries(in []series, points int, k hubloov1.ChartKind) ([]*hubloov1.ChartSeries, error) {
	if len(in) == 0 || len(in) > MaxSeries {
		return nil, card.Invalid("the chart needs 1 to %d series, not %d", MaxSeries, len(in))
	}
	if k == hubloov1.ChartKind_CHART_KIND_BAR && points*len(in) > MaxBars {
		return nil, card.Invalid(
			"a bar chart draws at most %d bars, labels times series, not %d: use fewer labels or a line chart",
			MaxBars, points*len(in))
	}
	built := make([]*hubloov1.ChartSeries, 0, len(in))
	names := make(map[string]bool, len(in))
	for i, s := range in {
		name := strings.TrimSpace(s.Name)
		switch {
		case name == "" && len(in) > 1:
			return nil, card.Invalid("series %d has no name, which a chart of several series needs", i+1)
		case !text.Fits(name, MaxNameLength):
			return nil, card.Invalid("the name of series %d has more than %d characters", i+1, MaxNameLength)
		case names[name]:
			return nil, card.Invalid("two series are named %q", name)
		}
		names[name] = true
		values, err := buildValues(s.Values, points)
		if err != nil {
			return nil, fmt.Errorf("series %d: %w", i+1, err)
		}
		built = append(built, &hubloov1.ChartSeries{Name: name, Values: values})
	}
	return built, nil
}

// buildValues checks the values of a series over points labels.
func buildValues(in []*float64, points int) ([]float64, error) {
	if len(in) != points {
		return nil, card.Invalid("it has %d values for %d labels: give one number per label", len(in), points)
	}
	values := make([]float64, 0, len(in))
	for i, v := range in {
		switch {
		case v == nil:
			return nil, card.Invalid("value %d is null: give one number per label", i+1)
		case math.IsNaN(*v) || math.IsInf(*v, 0):
			return nil, card.Invalid("value %d is not a finite number: give one number per label", i+1)
		case math.Abs(*v) > MaxMagnitude:
			return nil, card.Invalid("value %d is past %g, whatever its sign: change its unit", i+1, MaxMagnitude)
		}
		values = append(values, *v)
	}
	return values, nil
}

// fallback writes the chart as text, a line per label: its values, each after the name of its
// series when it has one, and the unit.
func fallback(c *hubloov1.ChartCard) string {
	lines := make([]string, 0, len(c.GetLabels()))
	for i, label := range c.GetLabels() {
		values := make([]string, 0, len(c.GetSeries()))
		for _, s := range c.GetSeries() {
			value := strconv.FormatFloat(s.GetValues()[i], 'f', -1, 64)
			if c.GetUnit() != "" {
				value += " " + c.GetUnit()
			}
			if s.GetName() != "" {
				value = s.GetName() + " " + value
			}
			values = append(values, value)
		}
		lines = append(lines, label+": "+strings.Join(values, ", "))
	}
	return strings.Join(lines, "\n")
}
