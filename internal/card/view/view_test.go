package view

import (
	"encoding/json"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	catalogue "github.com/hubloo/hubloo/internal/module/view"
)

// withBlock returns the JSON of a view card holding the one block given.
func withBlock(block string) json.RawMessage {
	return json.RawMessage(`{"title":"Migration","view":[` + block + `]}`)
}

// withActions returns the JSON of a view card of one row and the buttons given.
func withActions(actions string) json.RawMessage {
	return json.RawMessage(`{"title":"Migration","view":[{"row":{"text":"users"}}],"actions":[` + actions + `]}`)
}

// rows returns the JSON of n rows, separated by commas.
func rows(n int) string {
	return strings.TrimSuffix(strings.Repeat(`{"row":{"text":"users"}},`, n), ",")
}

// nested returns the JSON of a row nested in levels stacks.
func nested(levels int) string {
	return strings.Repeat(`{"stack":{"children":[`, levels) + `{"row":{"text":"users"}}` + strings.Repeat(`]}}`, levels)
}

func TestTheViewKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"PostgreSQL migration","key":"migration","view":[` +
			`{"section":{"title":"Tables","trailing_text":"34 / 120","children":[` +
			`{"progress_row":{"label":"Copied","fraction":0.28}},` +
			`{"collapsible_list":{"visible_count":2,"children":[` +
			`{"row":{"status":"succeeded","text":"users","mono":true,"trailing_value":"1.2M rows"}},` +
			`{"row":{"status":"running","text":"events","mono":true,"trailing_value":"2.1M / 9.8M"}},` +
			`{"row":{"status":"pending","text":"projects","mono":true,"muted":true}}]}}]}},` +
			`{"h_stack":{"children":[{"tile":{"label":"Rows copied","value":"3.4","unit":"M"}},` +
			`{"tile":{"label":"Rate","value":"41","unit":"k/s"}}]}},` +
			`{"external_link":{"label":"Migration plan","url":"https://wiki.example.com/migration"}}],` +
			`"actions":[{"id":"pause","label":"Pause","style":"primary","confirm":"Pause the migration?"}]}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"view":[{"row":{"text":"users"}}]}`),
			json.RawMessage(`{"title":"Migration","view":[]}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","view":[{"row":{"text":"users"}}]}`),
			json.RawMessage(`{"title":"Migration","key":"my key","view":[{"row":{"text":"users"}}]}`),
			json.RawMessage(`{"title":"Migration","key":"` + strings.Repeat("a", 65) + `","view":[{"row":{"text":"users"}}]}`),
			json.RawMessage(`{"title":"Migration","view":[{"row":{"text":"users"}}],"color":"red"}`),
			withBlock(`{}`),
			withBlock(`{"row":{"text":"users"},"tile":{"label":"Rate","value":"41"}}`),
			withBlock(`{"action_button":{"action_id":"pause","label":"Pause"}}`),
			withBlock(`{"row":{}}`),
			withBlock(`{"row":{"text":"` + strings.Repeat("a", 201) + `"}}`),
			withBlock(`{"row":{"text":"users","symbol":"folder","status":"failed"}}`),
			withBlock(`{"row":{"text":"users","symbol":"flame"}}`),
			withBlock(`{"row":{"text":"users","status":"great"}}`),
			withBlock(`{"row":{"text":"users","trailing_tone":"red"}}`),
			withBlock(`{"row":{"text":"users","trailing_diff":{"added":-1}}}`),
			withBlock(`{"row":{"text":"users","link":"javascript:alert(1)"}}`),
			withBlock(`{"section":{"title":"Tables","children":[]}}`),
			withBlock(`{"section":{"title":"Tables","link":"file:///etc/passwd","children":[{"row":{"text":"users"}}]}}`),
			withBlock(`{"section":{"title":"Tables","trailing_text":"` + strings.Repeat("a", 61) + `","children":[{"row":{"text":"users"}}]}}`),
			withBlock(`{"progress_row":{"label":"Copied"}}`),
			withBlock(`{"progress_row":{"label":"Copied","fraction":1.5}}`),
			withBlock(`{"progress_row":{"label":" ","fraction":0.5}}`),
			withBlock(`{"progress_row":{"label":"Copied","fraction":0.5,"tone":"loud"}}`),
			withBlock(`{"collapsible_list":{"visible_count":-1,"children":[{"row":{"text":"users"}}]}}`),
			withBlock(`{"collapsible_list":{"children":[]}}`),
			withBlock(`{"status_icon":{}}`),
			withBlock(`{"diff_stats":{"added":0,"removed":0}}`),
			withBlock(`{"diff_stats":{"added":3,"removed":-2}}`),
			withBlock(`{"tile":{"label":"Rate"}}`),
			withBlock(`{"tile":{"label":"Rate","value":"41","fraction":-0.1}}`),
			withBlock(`{"tile":{"label":"Rate","value":"41","unit":"` + strings.Repeat("a", 21) + `"}}`),
			withBlock(`{"external_link":{"url":"https://example.com"}}`),
			withBlock(`{"external_link":{"label":"Plan","url":"ftp://example.com/plan"}}`),
			withBlock(`{"stack":{"children":[]}}`),
			withBlock(`{"h_stack":{"children":[]}}`),
			withBlock(nested(4)),
			withBlock(rows(MaxNodes + 1)),
			withActions(`{"id":"a","label":"A"},{"id":"b","label":"B"},{"id":"c","label":"C"},{"id":"d","label":"D"}`),
			withActions(`{"id":"Pause!","label":"Pause"}`),
			withActions(`{"label":"Pause"}`),
			withActions(`{"id":"pause","label":"Pause"},{"id":"pause","label":"Stop"}`),
			withActions(`{"id":"pause","label":"Pause","style":"primary"},{"id":"stop","label":"Stop","style":"primary"}`),
			withActions(`{"id":"pause","label":"Pause","style":"loud"}`),
			withActions(`{"id":"pause","label":"` + strings.Repeat("a", 41) + `"}`),
			withActions(`{"id":"pause","label":" "}`),
			withActions(`{"id":"pause","label":"Pause","confirm":"` + strings.Repeat("a", 201) + `"}`),
		},
		Body: func(d card.Draft) bool {
			return d.Body.View != nil && len(d.Body.View.GetView().GetStack().GetChildren()) == 3
		},
	})
}

func TestTheFallbackReadsTheViewLineByLine(t *testing.T) {
	in := decode(t, `{"title":"Migration","view":[`+
		`{"section":{"title":"Tables","trailing_text":"34 / 120","children":[`+
		`{"progress_row":{"label":"Copied","fraction":0.28}},`+
		`{"progress_row":{"label":"Indexes","fraction":0.5,"value_text":"3 / 6"}},`+
		`{"row":{"status":"succeeded","text":"users","trailing_value":"1.2M rows"}},`+
		`{"row":{"symbol":"smallcircle.filled.circle","code":"a1b2c3","text":"Fix the build","trailing_diff":{"added":12,"removed":3}}}]}},`+
		`{"h_stack":{"divided":true,"children":[{"tile":{"label":"Rows copied","value":"3.4","unit":"M"}},`+
		`{"status_icon":{"status":"task_active"}},{"diff_stats":{"added":48}}]}},`+
		`{"section":{"children":[{"external_link":{"label":"Migration plan","url":"https://wiki.example.com/plan"}}]}}]}`)

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Equal(t, strings.Join([]string{
		"Tables: 34 / 120",
		"Copied: 28%",
		"Indexes: 3 / 6",
		"users · 1.2M rows (succeeded)",
		"a1b2c3 Fix the build +12 −3",
		"Rows copied: 3.4 M",
		"in progress",
		"+48",
		"Migration plan: https://wiki.example.com/plan",
	}, "\n"), d.Fallback)
	assert.Equal(t, "Migration", d.Title)
	assert.Equal(t, "rectangle.3.group", d.Symbol)
}

func TestEveryNodeOfTheViewCarriesTheVersionOfTheCatalogue(t *testing.T) {
	in := decode(t, `{"title":"Migration","view":[`+
		`{"section":{"title":"Tables","link":"https://wiki.example.com/tables","children":[`+
		`{"collapsible_list":{"children":[{"row":{"text":"users","link":"https://db.example.com/users"}}]}}]}},`+
		`{"h_stack":{"children":[{"tile":{"label":"Rate","value":"41"}},{"progress_row":{"label":"Copied","fraction":0}}]}},`+
		`{"stack":{"children":[{"status_icon":{"status":"failed"}},{"diff_stats":{"removed":2}},`+
		`{"external_link":{"label":"Plan","url":"https://wiki.example.com/plan"}}]}}]}`)

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	var visit func(v *hubloov1.View)
	count := 0
	visit = func(v *hubloov1.View) {
		count++
		assert.Equal(t, int32(catalogue.ComponentVersion), v.GetComponentVersion(), "the node %v", v)
		for _, child := range children(v) {
			visit(child)
		}
	}
	visit(d.Body.View.GetView())
	assert.Equal(t, 11, count, "the root and the ten components of the input")
}

func TestTheLinksOfTheViewAreStoredAsGiven(t *testing.T) {
	in := decode(t, `{"title":"Migration","view":[`+
		`{"section":{"title":"Tables","link":"https://wiki.example.com/tables","children":[`+
		`{"row":{"text":"users","link":"https://db.example.com/users"}},`+
		`{"external_link":{"label":" Plan ","url":"https://wiki.example.com/plan"}}]}}]}`)

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	section := d.Body.View.GetView().GetStack().GetChildren()[0].GetSection()
	assert.Equal(t, "https://wiki.example.com/tables", section.GetLink())
	assert.Equal(t, "https://db.example.com/users", section.GetChildren()[0].GetRow().GetLink())
	link := section.GetChildren()[1].GetExternalLink()
	assert.Equal(t, "https://wiki.example.com/plan", link.GetUrl())
	assert.Equal(t, "Plan", link.GetLabel())
}

func TestARowIsStoredAsTheAgentWroteIt(t *testing.T) {
	in := decode(t, `{"title":"Migration","view":[{"row":{"status":"running","code":" a1b2 ","text":" events ",`+
		`"mono":true,"muted":true,"trailing_value":" 2.1M / 9.8M ","trailing_tone":"warning","trailing_diff":{"added":4}}},`+
		`{"row":{"symbol":"terminal","text":"psql"}}]}`)

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	blocks := d.Body.View.GetView().GetStack().GetChildren()
	r := blocks[0].GetRow()
	assert.Equal(t, hubloov1.StatusKind_STATUS_KIND_RUNNING, r.GetStatus())
	assert.Equal(t, "a1b2", r.GetCode())
	assert.Equal(t, "events", r.GetText())
	assert.True(t, r.GetMono())
	assert.True(t, r.GetMuted())
	assert.Equal(t, "2.1M / 9.8M", r.GetTrailingValue())
	assert.Equal(t, hubloov1.Tone_TONE_WARNING, r.GetTrailingTone())
	assert.Equal(t, int32(4), r.GetTrailingDiff().GetAdded())
	assert.Equal(t, "terminal", blocks[1].GetRow().GetSymbol())
}

func TestARowCountingNoLineShowsNoDiff(t *testing.T) {
	in := decode(t, `{"title":"Migration","view":[{"row":{"text":"users","trailing_diff":{"added":0,"removed":0}}}]}`)

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Nil(t, d.Body.View.GetView().GetStack().GetChildren()[0].GetRow().GetTrailingDiff())
	assert.Equal(t, "users", d.Fallback)
}

func TestARowNeedsATextOrACode(t *testing.T) {
	in := decode(t, `{"title":"Commits","view":[{"row":{"code":"a1b2c3"}}]}`)

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Equal(t, "a1b2c3", d.Body.View.GetView().GetStack().GetChildren()[0].GetRow().GetCode())
}

func TestAFractionOfZeroIsKept(t *testing.T) {
	in := decode(t, `{"title":"Migration","view":[{"progress_row":{"label":"Copied","fraction":0}},`+
		`{"tile":{"label":"Disk","value":"0","unit":"GB","fraction":0}},{"tile":{"label":"Rate","value":"41"}}]}`)

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	blocks := d.Body.View.GetView().GetStack().GetChildren()
	assert.Zero(t, blocks[0].GetProgressRow().GetFraction())
	assert.Contains(t, d.Fallback, "Copied: 0%")
	assert.NotNil(t, blocks[1].GetTile().Fraction, "a tile at zero shows its bar")
	assert.Nil(t, blocks[2].GetTile().Fraction, "a tile without a fraction shows no bar")
}

func TestAFoldedListShowsFiveChildrenUnlessTold(t *testing.T) {
	in := decode(t, `{"title":"Tables","view":[{"collapsible_list":{"children":[`+rows(8)+`]}},`+
		`{"collapsible_list":{"visible_count":2,"more_label":" 6 more tables ","children":[`+rows(8)+`]}}]}`)

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	blocks := d.Body.View.GetView().GetStack().GetChildren()
	assert.Equal(t, int32(DefaultVisibleCount), blocks[0].GetCollapsibleList().GetVisibleCount())
	assert.Equal(t, int32(2), blocks[1].GetCollapsibleList().GetVisibleCount())
	assert.Equal(t, "6 more tables", blocks[1].GetCollapsibleList().GetMoreLabel())
}

func TestTheViewNestsFourLevelsAtMost(t *testing.T) {
	in := decode(t, `{"title":"Migration","view":[`+nested(3)+`]}`)

	_, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
}

func TestAnErrorNamesThePlaceOfTheNode(t *testing.T) {
	in := decode(t, `{"title":"Migration","view":[{"row":{"text":"users"}},`+
		`{"section":{"children":[{"row":{"text":"users"}},{"row":{"status":"great","text":"events"}}]}}]}`)

	_, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.Error(t, err)
	assert.Contains(t, err.Error(), "block 2: child 2: ")
}

func TestTheButtonsAreTheActionsOfTheCard(t *testing.T) {
	in := decode(t, `{"title":"Migration","key":" migration ","view":[{"row":{"text":"users"}}],"actions":[`+
		`{"id":"pause","label":" Pause ","style":"primary","confirm":" Pause the migration? "},`+
		`{"id":"stop-now","label":"Stop","style":"destructive"},{"id":"logs","label":"Logs"}]}`)

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Equal(t, "migration", d.Key)
	require.Len(t, d.Actions, 3)
	assert.Equal(t, "pause", d.Actions[0].GetActionId())
	assert.Equal(t, "Pause", d.Actions[0].GetLabel())
	assert.Equal(t, hubloov1.ActionButtonStyle_ACTION_BUTTON_STYLE_PRIMARY, d.Actions[0].GetStyle())
	assert.Equal(t, "Pause the migration?", d.Actions[0].GetConfirm())
	assert.Equal(t, hubloov1.ActionButtonStyle_ACTION_BUTTON_STYLE_DESTRUCTIVE, d.Actions[1].GetStyle())
	assert.Equal(t, hubloov1.ActionButtonStyle_ACTION_BUTTON_STYLE_UNSPECIFIED, d.Actions[2].GetStyle())
	assert.Empty(t, d.Actions[2].GetConfirm())
	assert.NotContains(t, d.Fallback, "Pause", "the buttons are drawn by the card, not read in its text")
}

func TestTheViewHoldsNoButtonOfAModule(t *testing.T) {
	in := decode(t, `{"title":"Migration","view":[{"row":{"text":"users"}}],"actions":[{"id":"pause","label":"Pause"}]}`)

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	var visit func(v *hubloov1.View)
	visit = func(v *hubloov1.View) {
		assert.Nil(t, v.GetActionButton())
		for _, child := range children(v) {
			visit(child)
		}
	}
	visit(d.Body.View.GetView())
}

func TestTheSchemaNamesEveryComponentANodeReads(t *testing.T) {
	var schema struct {
		Defs struct {
			Node struct {
				Properties map[string]json.RawMessage `json:"properties"`
			} `json:"node"`
		} `json:"$defs"`
	}
	require.NoError(t, json.Unmarshal(kind{}.Tool().InputSchema, &schema))

	typ := reflect.TypeFor[node]()
	tags := make([]string, 0, typ.NumField())
	for i := range typ.NumField() {
		tags = append(tags, typ.Field(i).Tag.Get("json"))
	}
	named := make([]string, 0, len(schema.Defs.Node.Properties))
	for name := range schema.Defs.Node.Properties {
		named = append(named, name)
	}
	slices.Sort(tags)
	slices.Sort(named)
	assert.Equal(t, tags, named)
}

// decode reads the input of the JSON s as the tool does.
func decode(t *testing.T, s string) input {
	t.Helper()
	dec := json.NewDecoder(strings.NewReader(s))
	dec.DisallowUnknownFields()
	var in input
	require.NoError(t, dec.Decode(&in))
	return in
}

// children returns the nodes v holds.
func children(v *hubloov1.View) []*hubloov1.View {
	switch {
	case v.GetSection() != nil:
		return v.GetSection().GetChildren()
	case v.GetCollapsibleList() != nil:
		return v.GetCollapsibleList().GetChildren()
	case v.GetStack() != nil:
		return v.GetStack().GetChildren()
	case v.GetHStack() != nil:
		return v.GetHStack().GetChildren()
	}
	return nil
}
