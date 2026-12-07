package timeline

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// events returns the JSON of n valid events.
func events(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = fmt.Sprintf(`{"at":"2026-12-07T09:%02d:00Z","title":"Step %d"}`, i, i)
	}
	return "[" + strings.Join(items, ",") + "]"
}

// withEvent returns the JSON of a timeline holding the one event given.
func withEvent(event string) json.RawMessage {
	return json.RawMessage(`{"title":"Deploy","events":[` + event + `]}`)
}

func TestTheTimelineKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"Deploy","events":[` +
			`{"at":"2026-12-07T09:00:00Z","title":"Build started"},` +
			`{"at":"2026-12-07T09:04:00+01:00","title":"Tests failed","detail":"2 of 140","status":"failure",` +
			`"links":[{"label":"Logs","url":"https://ci.example.com/run/1"}]}]}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"events":[{"at":"2026-12-07T09:00:00Z","title":"x"}]}`),
			json.RawMessage(`{"title":"Deploy","events":[]}`),
			json.RawMessage(`{"title":"Deploy","events":` + events(31) + `}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","events":` + events(1) + `}`),
			withEvent(`{"at":"yesterday","title":"x"}`),
			withEvent(`{"at":"2026-12-07T09:00:00Z"}`),
			withEvent(`{"at":"2026-12-07T09:00:00Z","title":"` + strings.Repeat("a", 201) + `"}`),
			withEvent(`{"at":"2026-12-07T09:00:00Z","title":"x","detail":"` + strings.Repeat("a", 501) + `"}`),
			withEvent(`{"at":"2026-12-07T09:00:00Z","title":"x","status":"great"}`),
			withEvent(`{"at":"2026-12-07T09:00:00Z","title":"x","links":[{"label":"Run","url":"javascript:alert(1)"}]}`),
			withEvent(`{"at":"2026-12-07T09:00:00Z","title":"x","links":[{"label":"Run","url":"https://"}]}`),
			withEvent(`{"at":"2026-12-07T09:00:00Z","title":"x","links":[{"url":"https://example.com"}]}`),
			withEvent(`{"at":"2026-12-07T09:00:00Z","title":"x","links":[` +
				strings.Repeat(`{"label":"a","url":"https://a.io"},`, 4) + `{"label":"a","url":"https://a.io"}]}`),
			json.RawMessage(`{"title":"Deploy","events":` + events(1) + `,"color":"red"}`),
		},
		Body: func(d card.Draft) bool { return d.Body.Timeline != nil && len(d.Body.Timeline.GetEvents()) == 2 },
	})
}

func TestTimelineFallbackListsTheEvents(t *testing.T) {
	in := input{Title: "Deploy", Events: []event{
		{At: "2026-12-07T09:00:00Z", Title: "Build started"},
		{At: "2026-12-07T09:04:00Z", Title: "Tests failed", Status: "failure"},
	}}

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Equal(t, "Deploy", d.Title)
	assert.Equal(t, "09:00 Build started\n09:04 Tests failed", d.Fallback)
	assert.Equal(t, "clock", d.Symbol)
}

func TestAnEventWithoutStatusIsNeutral(t *testing.T) {
	in := input{Title: "Deploy", Events: []event{{At: "2026-12-07T09:00:00Z", Title: "Build started"}}}

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Equal(t, hubloov1.TimelineStatus_TIMELINE_STATUS_NEUTRAL, d.Body.Timeline.GetEvents()[0].GetStatus())
}

func TestTheStatusOfAnEventIsStoredAsNamed(t *testing.T) {
	for name, want := range map[string]hubloov1.TimelineStatus{
		"neutral":   hubloov1.TimelineStatus_TIMELINE_STATUS_NEUTRAL,
		"success":   hubloov1.TimelineStatus_TIMELINE_STATUS_SUCCESS,
		"attention": hubloov1.TimelineStatus_TIMELINE_STATUS_ATTENTION,
		"failure":   hubloov1.TimelineStatus_TIMELINE_STATUS_FAILURE,
	} {
		t.Run(name, func(t *testing.T) {
			in := input{Title: "Deploy", Events: []event{{At: "2026-12-07T09:00:00Z", Title: "x", Status: name}}}

			d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

			require.NoError(t, err)
			assert.Equal(t, want, d.Body.Timeline.GetEvents()[0].GetStatus())
		})
	}
}

func TestTheLinksAndTheDetailOfAnEventAreStoredTrimmed(t *testing.T) {
	in := input{Title: "Deploy", Events: []event{{
		At: "2026-12-07T09:00:00Z", Title: "x", Detail: "  2 of 140  ",
		Links: []link{{Label: " Logs ", URL: "https://ci.example.com/run/1"}},
	}}}

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	e := d.Body.Timeline.GetEvents()[0]
	assert.Equal(t, "2 of 140", e.GetDetail())
	require.Len(t, e.GetLinks(), 1)
	assert.Equal(t, "Logs", e.GetLinks()[0].GetLabel())
	assert.Equal(t, "https://ci.example.com/run/1", e.GetLinks()[0].GetUrl())
}

func TestTheFallbackKeepsTheOffsetOfTheAgent(t *testing.T) {
	in := input{Title: "Deploy", Events: []event{{At: "2026-12-07T09:04:00+01:00", Title: "Tests failed"}}}

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Equal(t, "09:04 Tests failed", d.Fallback)
}
