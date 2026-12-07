package form

import (
	"encoding/json"
	"math"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// release is the input of a form with a field of each type.
const release = `{"title":"Prepare release 1.9","fields":[` +
	`{"id":"bump","type":"choice","label":"Version","options":["patch","minor","major"],"default":"minor"},` +
	`{"id":"branch","type":"text","label":"Branch","hint":"In kebab-case, after release/","default":"release/1.9.0",` +
	`"placeholder":"release/x.y.z"},` +
	`{"id":"draft","type":"toggle","label":"Publish as a draft","default":true},` +
	`{"id":"reviewers","type":"number","label":"Reviewers","min":1,"max":5,"integer":true,"default":2,"required":true},` +
	`{"id":"notes","type":"text","label":"Notes","multiline":true}]}`

// withField returns the JSON of a form holding the one field given.
func withField(field string) json.RawMessage {
	return json.RawMessage(`{"title":"Release","fields":[` + field + `]}`)
}

// fields returns the JSON of n valid fields.
func fields(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = `{"id":"f` + strings.Repeat("x", i) + `","type":"toggle","label":"Toggle"}`
	}
	return "[" + strings.Join(items, ",") + "]"
}

// built returns the card the input in makes, as Cards would show it.
func built(t *testing.T, in input) *hubloov1.Card {
	t.Helper()
	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)
	require.NoError(t, err)
	c, err := d.Card()
	require.NoError(t, err)
	return c
}

// releaseCard returns the card of the input release.
func releaseCard(t *testing.T) *hubloov1.Card {
	t.Helper()
	var in input
	require.NoError(t, json.Unmarshal([]byte(release), &in))
	return built(t, in)
}

// answer returns the answer of the form holding values.
func answer(values ...*hubloov1.FormValue) *hubloov1.CardAnswer {
	return &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Form{Form: &hubloov1.FormAnswer{Values: values}}}
}

func textValue(id, s string) *hubloov1.FormValue {
	return &hubloov1.FormValue{FieldId: id, Value: &hubloov1.FormValue_Text{Text: s}}
}

func choiceValue(id, s string) *hubloov1.FormValue {
	return &hubloov1.FormValue{FieldId: id, Value: &hubloov1.FormValue_Choice{Choice: s}}
}

// draft is the value of the toggle of the release form.
func draft(on bool) *hubloov1.FormValue {
	return &hubloov1.FormValue{FieldId: "draft", Value: &hubloov1.FormValue_Toggle{Toggle: on}}
}

func numberValue(id string, n float64) *hubloov1.FormValue {
	return &hubloov1.FormValue{FieldId: id, Value: &hubloov1.FormValue_Number{Number: n}}
}

// sent is an answer the release form takes.
func sent() *hubloov1.CardAnswer {
	return answer(choiceValue("bump", "minor"), textValue("branch", "release/1.9.0"), draft(true),
		numberValue("reviewers", 2))
}

func TestTheFormKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Ask(t, card.Asking[input](kind{}), kindtest.AskCase[input]{
		Case: kindtest.Case[input]{
			Valid: json.RawMessage(release),
			Invalid: []json.RawMessage{
				json.RawMessage(`{"fields":` + fields(1) + `}`),
				json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","fields":` + fields(1) + `}`),
				json.RawMessage(`{"title":"Release","fields":[]}`),
				json.RawMessage(`{"title":"Release","fields":` + fields(6) + `}`),
				json.RawMessage(`{"title":"Release","fields":` + fields(1) + `,"submit_label":"Ship it"}`),
				withField(`{"type":"toggle","label":"Draft"}`),
				withField(`{"id":"1st","type":"toggle","label":"Draft"}`),
				withField(`{"id":"a b","type":"toggle","label":"Draft"}`),
				withField(`{"id":"` + strings.Repeat("a", 41) + `","type":"toggle","label":"Draft"}`),
				withField(`{"id":"draft","type":"toggle"}`),
				withField(`{"id":"draft","type":"toggle","label":"` + strings.Repeat("a", 121) + `"}`),
				withField(`{"id":"draft","type":"toggle","label":"Draft","hint":"` + strings.Repeat("a", 201) + `"}`),
				withField(`{"id":"draft","type":"date","label":"Draft"}`),
				withField(`{"id":"draft","label":"Draft"}`),
				withField(`{"id":"draft","type":"toggle","label":"Draft","color":"red"}`),
				json.RawMessage(`{"title":"Release","fields":[` +
					`{"id":"draft","type":"toggle","label":"A"},{"id":"draft","type":"toggle","label":"B"}]}`),
			},
			Body: func(d card.Draft) bool {
				f := d.Body.Form
				return f != nil && len(f.GetFields()) == 5 && f.GetFields()[0].GetChoice() != nil &&
					f.GetFields()[1].GetText() != nil && f.GetFields()[2].GetToggle() != nil &&
					f.GetFields()[3].GetNumber() != nil && f.GetFields()[4].GetText().GetMultiline()
			},
		},
		Answer: sent(),
		Wrong:  &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Approval{Approval: &hubloov1.ApprovalAnswer{}}},
	})
}

func TestTheFormIsMarkedAndFallsBackToItsFields(t *testing.T) {
	var in input
	require.NoError(t, json.Unmarshal([]byte(release), &in))

	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.NoError(t, err)
	assert.Equal(t, "Prepare release 1.9", d.Title)
	assert.Equal(t, "list.bullet.rectangle", d.Symbol)
	assert.Empty(t, d.Key)
	assert.Equal(t, "Version (patch, minor, major): minor\n"+
		"Branch: release/1.9.0\n"+
		"Publish as a draft: on\n"+
		"Reviewers: 2\n"+
		"Notes", d.Fallback)
}

func TestEachTypeOfFieldIsStoredWithItsDefault(t *testing.T) {
	c := releaseCard(t)
	f := c.GetForm().GetFields()

	assert.Equal(t, "bump", f[0].GetFieldId())
	assert.Equal(t, []string{"patch", "minor", "major"}, f[0].GetChoice().GetOptions())
	assert.Equal(t, "minor", f[0].GetChoice().GetDefaultValue())

	assert.Equal(t, "In kebab-case, after release/", f[1].GetHint())
	assert.Equal(t, "release/1.9.0", f[1].GetText().GetDefaultValue())
	assert.Equal(t, "release/x.y.z", f[1].GetText().GetPlaceholder())
	assert.False(t, f[1].GetText().GetMultiline())

	assert.True(t, f[2].GetToggle().GetDefaultValue())

	n := f[3].GetNumber()
	require.NotNil(t, n.DefaultValue)
	require.NotNil(t, n.Min)
	require.NotNil(t, n.Max)
	assert.InDelta(t, 2.0, n.GetDefaultValue(), 0)
	assert.InDelta(t, 1.0, n.GetMin(), 0)
	assert.InDelta(t, 5.0, n.GetMax(), 0)
	assert.True(t, n.GetInteger())
	assert.True(t, f[3].GetRequired())

	assert.Empty(t, f[4].GetText().GetDefaultValue())
	assert.True(t, f[4].GetText().GetMultiline())
}

func TestAFieldWithoutDefaultStartsEmpty(t *testing.T) {
	in := input{Title: "Release", Fields: []field{
		{ID: "bump", Type: typeChoice, Label: "Version", Options: []string{"patch", "minor"}},
		{ID: "draft", Type: typeToggle, Label: "Draft", Default: json.RawMessage(`null`)},
		{ID: "count", Type: typeNumber, Label: "Count"},
	}}

	f := built(t, in).GetForm().GetFields()

	assert.Empty(t, f[0].GetChoice().GetDefaultValue())
	assert.False(t, f[1].GetToggle().GetDefaultValue())
	assert.Nil(t, f[2].GetNumber().DefaultValue)
	assert.Nil(t, f[2].GetNumber().Min)
	assert.Nil(t, f[2].GetNumber().Max)
}

func TestTheTextsOfAFieldAreStoredTrimmed(t *testing.T) {
	in := input{Title: "Release", Fields: []field{
		{
			ID: "branch", Type: typeText, Label: " Branch ", Hint: " kebab-case ", Placeholder: " release/x ",
			Default: json.RawMessage(`"  release/1.9.0 "`),
		},
		{ID: "bump", Type: typeChoice, Label: "Version", Options: []string{" patch ", "minor"}, Default: json.RawMessage(`" patch"`)},
	}}

	f := built(t, in).GetForm().GetFields()

	assert.Equal(t, "Branch", f[0].GetLabel())
	assert.Equal(t, "kebab-case", f[0].GetHint())
	assert.Equal(t, "release/x", f[0].GetText().GetPlaceholder())
	assert.Equal(t, "release/1.9.0", f[0].GetText().GetDefaultValue())
	assert.Equal(t, []string{"patch", "minor"}, f[1].GetChoice().GetOptions())
	assert.Equal(t, "patch", f[1].GetChoice().GetDefaultValue())
}

func TestAToggleIsNeverRequired(t *testing.T) {
	in := input{Title: "Release", Fields: []field{{ID: "draft", Type: typeToggle, Label: "Draft", Required: true}}}

	assert.False(t, built(t, in).GetForm().GetFields()[0].GetRequired())
}

func TestABadFieldIsRefusedByItsPlace(t *testing.T) {
	for name, field := range map[string]string{
		"a text default not a string":     `{"id":"a","type":"text","label":"A","default":3}`,
		"a text default too long":         `{"id":"a","type":"text","label":"A","default":"` + strings.Repeat("a", 2001) + `"}`,
		"a line break on one line":        `{"id":"a","type":"text","label":"A","default":"a\nb"}`,
		"a placeholder too long":          `{"id":"a","type":"text","label":"A","placeholder":"` + strings.Repeat("a", 121) + `"}`,
		"a choice of one option":          `{"id":"a","type":"choice","label":"A","options":["x"]}`,
		"a choice of eleven options":      `{"id":"a","type":"choice","label":"A","options":["1","2","3","4","5","6","7","8","9","10","11"]}`,
		"a blank option":                  `{"id":"a","type":"choice","label":"A","options":["x"," "]}`,
		"an option too long":              `{"id":"a","type":"choice","label":"A","options":["x","` + strings.Repeat("a", 81) + `"]}`,
		"an option repeated":              `{"id":"a","type":"choice","label":"A","options":["x"," x"]}`,
		"a choice default not an option":  `{"id":"a","type":"choice","label":"A","options":["x","y"],"default":"z"}`,
		"a choice default not a string":   `{"id":"a","type":"choice","label":"A","options":["x","y"],"default":true}`,
		"a toggle default not a boolean":  `{"id":"a","type":"toggle","label":"A","default":"yes"}`,
		"a number default not a number":   `{"id":"a","type":"number","label":"A","default":"3"}`,
		"a number default too large":      `{"id":"a","type":"number","label":"A","default":1e16}`,
		"a number default below the min":  `{"id":"a","type":"number","label":"A","min":2,"default":1}`,
		"a number default above the max":  `{"id":"a","type":"number","label":"A","max":2,"default":3}`,
		"a whole default with a fraction": `{"id":"a","type":"number","label":"A","integer":true,"default":1.5}`,
		"a whole min with a fraction":     `{"id":"a","type":"number","label":"A","integer":true,"min":0.5}`,
		"a max too large":                 `{"id":"a","type":"number","label":"A","max":-1e16}`,
		"a min above the max":             `{"id":"a","type":"number","label":"A","min":3,"max":2}`,
		"options on a text":               `{"id":"a","type":"text","label":"A","options":["x","y"]}`,
		"a placeholder on a choice":       `{"id":"a","type":"choice","label":"A","options":["x","y"],"placeholder":"x"}`,
		"multiline on a number":           `{"id":"a","type":"number","label":"A","multiline":true}`,
		"a min on a text":                 `{"id":"a","type":"text","label":"A","min":1}`,
		"a max on a toggle":               `{"id":"a","type":"toggle","label":"A","max":1}`,
		"integer on a choice":             `{"id":"a","type":"choice","label":"A","options":["x","y"],"integer":true}`,
	} {
		t.Run(name, func(t *testing.T) {
			var in input
			require.NoError(t, json.Unmarshal(
				[]byte(`{"title":"Release","fields":[{"id":"ok","type":"toggle","label":"Ok"},`+field+`]}`), &in))

			_, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
			assert.Contains(t, err.Error(), "field 2")
		})
	}
}

func TestTheAgentReadsTheValuesByTheIDOfTheirFields(t *testing.T) {
	out, err := kind{}.Reply(t.Context(), releaseCard(t), sent())

	require.NoError(t, err)
	assert.Equal(t, "The user sent the form, by the id of each field, null for a field left empty:\n"+
		`{"bump":"minor","branch":"release/1.9.0","draft":true,"reviewers":2,"notes":null}`, out)
}

func TestAValueReadsAsJSONWhateverItHolds(t *testing.T) {
	c := releaseCard(t)
	a := answer(
		draft(false), numberValue("reviewers", 3), textValue("notes", "Say \"hi\" <b>\n& go"))

	out, err := kind{}.Reply(t.Context(), c, a)

	require.NoError(t, err)
	assert.True(t, strings.HasSuffix(out,
		`{"bump":null,"branch":null,"draft":false,"reviewers":3,"notes":"Say \"hi\" <b>\n& go"}`), out)
}

func TestANumberReadsAsTheAgentWritesIt(t *testing.T) {
	in := input{Title: "Tune", Fields: []field{{ID: "ratio", Type: typeNumber, Label: "Ratio"}}}

	out, err := kind{}.Reply(t.Context(), built(t, in), answer(numberValue("ratio", 0.25)))

	require.NoError(t, err)
	assert.True(t, strings.HasSuffix(out, `{"ratio":0.25}`), out)
}

func TestAnAnswerTheFormDoesNotTakeIsRefusedWithoutQuotingIt(t *testing.T) {
	const secret = "s3cr3t-value"
	for name, a := range map[string]*hubloov1.CardAnswer{
		"a field the form lacks": answer(draft(true), numberValue("reviewers", 2),
			textValue(secret, "x")),
		"a field twice": answer(draft(true), numberValue("reviewers", 2),
			textValue("branch", secret), textValue("branch", secret)),
		"a value of another kind": answer(draft(true), numberValue("reviewers", 2),
			choiceValue("branch", secret)),
		"a value of no kind": answer(draft(true), numberValue("reviewers", 2),
			&hubloov1.FormValue{FieldId: "branch"}),
		"a blank text": answer(draft(true), numberValue("reviewers", 2),
			textValue("branch", "  \n")),
		"a text too long": answer(draft(true), numberValue("reviewers", 2),
			textValue("notes", secret+strings.Repeat("a", 2000))),
		"an option the field lacks": answer(draft(true), numberValue("reviewers", 2),
			choiceValue("bump", secret)),
		"a number below the min": answer(draft(true), numberValue("reviewers", 0)),
		"a number above the max": answer(draft(true), numberValue("reviewers", 6)),
		"a fraction of a whole":  answer(draft(true), numberValue("reviewers", 2.5)),
		"a number not a number":  answer(draft(true), numberValue("reviewers", math.NaN())),
		"a number infinite":      answer(draft(true), numberValue("reviewers", math.Inf(1))),
		"a required field empty": answer(draft(true)),
		"a toggle without value": answer(numberValue("reviewers", 2)),
		"no form":                {Answer: &hubloov1.CardAnswer_Form{}},
		"the answer of a choice": {Answer: &hubloov1.CardAnswer_Choice{Choice: &hubloov1.ChoiceAnswer{}}},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := kind{}.Reply(t.Context(), releaseCard(t), a)

			require.ErrorIs(t, err, card.ErrInvalidAnswer)
			assert.NotContains(t, err.Error(), secret)
		})
	}
}

func TestATextOfAnyLengthWithinTheCapIsTaken(t *testing.T) {
	a := answer(draft(true), numberValue("reviewers", 2),
		textValue("notes", strings.Repeat("é", MaxTextLength)))

	_, err := kind{}.Reply(t.Context(), releaseCard(t), a)

	require.NoError(t, err)
}

func TestANumberWithoutBoundsTakesAnyFiniteNumber(t *testing.T) {
	in := input{Title: "Tune", Fields: []field{{ID: "ratio", Type: typeNumber, Label: "Ratio", Required: true}}}
	c := built(t, in)

	for _, n := range []float64{-MaxNumber, -0.5, 0, 0.125, MaxNumber} {
		_, err := kind{}.Reply(t.Context(), c, answer(numberValue("ratio", n)))
		require.NoError(t, err, n)
	}
	_, err := kind{}.Reply(t.Context(), c, answer(numberValue("ratio", MaxNumber*10)))
	require.ErrorIs(t, err, card.ErrInvalidAnswer)
}
