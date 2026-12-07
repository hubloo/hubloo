// Package form is the card of the tool ask_form: a few fields the user fills in at once, each
// starting from the value the agent proposes. It asks as request_approval does: an Asking whose
// Reply checks the values against the fields and gives the agent each of them.
package form

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool ask_form in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-form", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the form holds.
	MaxTitleLength = 120
	// MaxFields is the most fields a form holds.
	MaxFields = 5
	// MaxLabelLength is the most characters the label of a field holds.
	MaxLabelLength = 120
	// MaxHintLength is the most characters the hint of a field holds.
	MaxHintLength = 200
	// MaxPlaceholderLength is the most characters the placeholder of a text field holds.
	MaxPlaceholderLength = 120
	// MaxTextLength is the most characters the text of a text field holds, proposed or answered.
	MaxTextLength = 2000
	// MinOptions is the fewest options a choice field holds.
	MinOptions = 2
	// MaxOptions is the most options a choice field holds.
	MaxOptions = 10
	// MaxOptionLength is the most characters an option holds.
	MaxOptionLength = 80
	// MaxNumber is the largest magnitude of a number, proposed or answered: a whole number stays
	// exact as a double up to it.
	MaxNumber = 1e15
)

// The types of field the agent names.
const (
	typeText   = "text"
	typeChoice = "choice"
	typeToggle = "toggle"
	typeNumber = "number"
)

// fieldID is what the id of a field looks like: a name the agent reads back in the answer.
var fieldID = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9_-]{0,39}$`)

// New returns the tool ask_form, which asks through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives ask_form.
type input struct {
	Title  string  `json:"title"`
	Fields []field `json:"fields"`
}

// field is one field of the input. Default holds a string, a boolean or a number, as Type takes;
// the properties after it belong to one type each.
type field struct {
	ID          string          `json:"id"`
	Type        string          `json:"type"`
	Label       string          `json:"label"`
	Hint        string          `json:"hint"`
	Required    bool            `json:"required"`
	Default     json.RawMessage `json:"default"`
	Placeholder string          `json:"placeholder"`
	Multiline   bool            `json:"multiline"`
	Options     []string        `json:"options"`
	Min         *float64        `json:"min"`
	Max         *float64        `json:"max"`
	Integer     bool            `json:"integer"`
}

// kind is the Kind of the cards of ask_form.
type kind struct{}

var (
	_ card.Kind[input]   = kind{}
	_ card.Asking[input] = kind{}
)

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "ask_form",
		Description: "Asks the user to fill in a small form card, up to five fields at once (text, choice, " +
			"toggle, number), and waits for the values. Use it when you need several answers together " +
			"before you go on, such as the version, the branch and the options of a release. Give each " +
			"field the default you would pick, so the user often only has to send the form. The answer " +
			"gives the value of each field by its id, null for a field left empty.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the form is for, in a few words, such as Prepare release 1.9.","minLength":1,"maxLength":120},` +
			`"fields":{"type":"array","description":"The fields, in the order to show them.","minItems":1,"maxItems":5,` +
			`"items":{"type":"object","properties":{` +
			`"id":{"type":"string","description":"The name the answer gives the value of the field by.","pattern":"^[A-Za-z][A-Za-z0-9_-]{0,39}$"},` +
			`"type":{"type":"string","enum":["text","choice","toggle","number"]},` +
			`"label":{"type":"string","description":"What the field asks, in a few words.","minLength":1,"maxLength":120},` +
			`"hint":{"type":"string","description":"A line under the field, such as the rule its value follows.","maxLength":200},` +
			`"required":{"type":"boolean","description":"Whether the form sends only once the field holds a value; a toggle always holds one."},` +
			`"default":{"type":["string","boolean","number"],"description":"The value the field starts with, as its type takes: a text, ` +
			`one of the options, true or false, or a number."},` +
			`"placeholder":{"type":"string","description":"For text: an example of a value, shown while the field is empty.","maxLength":120},` +
			`"multiline":{"type":"boolean","description":"For text: whether the text runs over several lines."},` +
			`"options":{"type":"array","description":"For choice: the options, each distinct.","minItems":2,"maxItems":10,` +
			`"items":{"type":"string","minLength":1,"maxLength":80}},` +
			`"min":{"type":"number","description":"For number: the least it may be."},` +
			`"max":{"type":"number","description":"For number: the most it may be."},` +
			`"integer":{"type":"boolean","description":"For number: whether it is whole."}},` +
			`"required":["id","type","label"],"additionalProperties":false}}},` +
			`"required":["title","fields"],"additionalProperties":false}`),
	}
}

func (kind) Build(_ context.Context, _ card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	if len(in.Fields) == 0 || len(in.Fields) > MaxFields {
		return card.Draft{}, card.Invalid("a form holds 1 to %d fields, not %d", MaxFields, len(in.Fields))
	}
	body := &hubloov1.FormCard{}
	lines := make([]string, 0, len(in.Fields))
	for i, f := range in.Fields {
		built, err := buildField(f)
		if err != nil {
			return card.Draft{}, fmt.Errorf("field %d: %w", i+1, err)
		}
		if slices.ContainsFunc(body.Fields, func(other *hubloov1.FormField) bool {
			return other.GetFieldId() == built.GetFieldId()
		}) {
			return card.Draft{}, card.Invalid("field %d: the id %s is the id of another field", i+1, built.GetFieldId())
		}
		body.Fields = append(body.Fields, built)
		lines = append(lines, fallbackLine(built))
	}
	return card.Draft{
		Title:    title,
		Fallback: strings.Join(lines, "\n"),
		Symbol:   "list.bullet.rectangle",
		Body:     card.Body{Form: body},
	}, nil
}

// Reply accepts the values of the fields the user sent and gives them to the agent, as a JSON
// object by the id of each field, in the order of the fields: null for a field left empty.
func (kind) Reply(_ context.Context, c *hubloov1.Card, a *hubloov1.CardAnswer) (string, error) {
	answer, ok := a.GetAnswer().(*hubloov1.CardAnswer_Form)
	if !ok {
		return "", fmt.Errorf("%w: a form card takes the values of its fields", card.ErrInvalidAnswer)
	}
	fields := c.GetForm().GetFields()
	values, err := valuesByField(fields, answer.Form.GetValues())
	if err != nil {
		return "", err
	}
	object := make([]string, 0, len(fields))
	for _, f := range fields {
		object = append(object, marshal(f.GetFieldId())+":"+valueJSON(values[f.GetFieldId()]))
	}
	return "The user sent the form, by the id of each field, null for a field left empty:\n{" +
		strings.Join(object, ",") + "}", nil
}

// valuesByField returns the values by the id of their field, once each is checked against its
// field: a value of a field the form lacks, a second value of a field, a value of the wrong kind
// or out of its bounds, and a required field or a toggle left without one are refused. The errors
// never quote the answer.
func valuesByField(
	fields []*hubloov1.FormField, values []*hubloov1.FormValue,
) (map[string]*hubloov1.FormValue, error) {
	byID := make(map[string]*hubloov1.FormField, len(fields))
	for _, f := range fields {
		byID[f.GetFieldId()] = f
	}
	found := make(map[string]*hubloov1.FormValue, len(values))
	for _, v := range values {
		f, ok := byID[v.GetFieldId()]
		switch {
		case !ok:
			return nil, fmt.Errorf("%w: the answer gives a field the form lacks", card.ErrInvalidAnswer)
		case found[v.GetFieldId()] != nil:
			return nil, fmt.Errorf("%w: the answer gives a field twice", card.ErrInvalidAnswer)
		case !takes(f, v):
			return nil, fmt.Errorf("%w: the answer gives a field a value it does not take", card.ErrInvalidAnswer)
		}
		found[v.GetFieldId()] = v
	}
	for _, f := range fields {
		_, toggle := f.GetKind().(*hubloov1.FormField_Toggle)
		if found[f.GetFieldId()] == nil && (f.GetRequired() || toggle) {
			return nil, fmt.Errorf("%w: the answer leaves a field without the value it needs", card.ErrInvalidAnswer)
		}
	}
	return found, nil
}

// takes tells whether the field f takes the value v: one of its kind, within its bounds.
func takes(f *hubloov1.FormField, v *hubloov1.FormValue) bool {
	switch value := v.GetValue().(type) {
	case *hubloov1.FormValue_Text:
		field := f.GetText()
		return field != nil && strings.TrimSpace(value.Text) != "" && text.Fits(value.Text, MaxTextLength)
	case *hubloov1.FormValue_Choice:
		return f.GetChoice() != nil && slices.Contains(f.GetChoice().GetOptions(), value.Choice)
	case *hubloov1.FormValue_Toggle:
		return f.GetToggle() != nil
	case *hubloov1.FormValue_Number:
		field := f.GetNumber()
		return field != nil && finite(value.Number) && (!field.GetInteger() || whole(value.Number)) &&
			within(value.Number, field)
	}
	return false
}

// valueJSON is the JSON of the value v: a string, a boolean or a number, null for none.
func valueJSON(v *hubloov1.FormValue) string {
	switch value := v.GetValue().(type) {
	case *hubloov1.FormValue_Text:
		return marshal(value.Text)
	case *hubloov1.FormValue_Choice:
		return marshal(value.Choice)
	case *hubloov1.FormValue_Toggle:
		return strconv.FormatBool(value.Toggle)
	case *hubloov1.FormValue_Number:
		return formatNumber(value.Number)
	}
	return "null"
}

// marshal is the JSON string of s, its characters written as they are rather than escaped for
// HTML.
func marshal(s string) string {
	var b strings.Builder
	encoder := json.NewEncoder(&b)
	encoder.SetEscapeHTML(false)
	// A string always encodes.
	_ = encoder.Encode(s)
	return strings.TrimSuffix(b.String(), "\n")
}

// buildField checks f and makes its message.
func buildField(f field) (*hubloov1.FormField, error) {
	if !fieldID.MatchString(f.ID) {
		return nil, card.Invalid("the id is a letter, then up to 39 letters, digits, _ or -")
	}
	label, err := card.Required("label", f.Label, MaxLabelLength)
	if err != nil {
		return nil, err
	}
	hint := strings.TrimSpace(f.Hint)
	if !text.Fits(hint, MaxHintLength) {
		return nil, card.Invalid("the hint has more than %d characters", MaxHintLength)
	}
	if !slices.Contains([]string{typeText, typeChoice, typeToggle, typeNumber}, f.Type) {
		return nil, card.Invalid("the type %q is none of text, choice, toggle and number", f.Type)
	}
	if name := foreign(f); name != "" {
		return nil, card.Invalid("a %s field takes no %s", f.Type, name)
	}
	built := &hubloov1.FormField{FieldId: f.ID, Label: label, Hint: hint, Required: f.Required}
	switch f.Type {
	case typeText:
		built.Kind, err = textField(f)
	case typeChoice:
		built.Kind, err = choiceField(f)
	case typeToggle:
		// A toggle always holds a value: nothing is left to require.
		built.Required = false
		built.Kind, err = toggleField(f)
	default:
		built.Kind, err = numberField(f)
	}
	if err != nil {
		return nil, err
	}
	return built, nil
}

// foreign names the first property of f that its type does not take, empty for none: the agent
// learns that it set one in vain rather than see it ignored.
func foreign(f field) string {
	for _, property := range []struct {
		name, of string
		set      bool
	}{
		{"placeholder", typeText, f.Placeholder != ""},
		{"multiline", typeText, f.Multiline},
		{"options", typeChoice, f.Options != nil},
		{"min", typeNumber, f.Min != nil},
		{"max", typeNumber, f.Max != nil},
		{"integer", typeNumber, f.Integer},
	} {
		if property.set && property.of != f.Type {
			return property.name
		}
	}
	return ""
}

func textField(f field) (*hubloov1.FormField_Text, error) {
	value, err := stringDefault(f.Default, typeText)
	if err != nil {
		return nil, err
	}
	switch {
	case !text.Fits(value, MaxTextLength):
		return nil, card.Invalid("the default has more than %d characters", MaxTextLength)
	case !f.Multiline && strings.ContainsAny(value, "\r\n"):
		return nil, card.Invalid("the default of a text on one line holds a line break: set multiline")
	}
	placeholder := strings.TrimSpace(f.Placeholder)
	if !text.Fits(placeholder, MaxPlaceholderLength) {
		return nil, card.Invalid("the placeholder has more than %d characters", MaxPlaceholderLength)
	}
	return &hubloov1.FormField_Text{Text: &hubloov1.FormTextField{
		DefaultValue: value, Placeholder: placeholder, Multiline: f.Multiline,
	}}, nil
}

func choiceField(f field) (*hubloov1.FormField_Choice, error) {
	if len(f.Options) < MinOptions || len(f.Options) > MaxOptions {
		return nil, card.Invalid("a choice holds %d to %d options, not %d", MinOptions, MaxOptions, len(f.Options))
	}
	options := make([]string, 0, len(f.Options))
	for i, o := range f.Options {
		option, err := card.Required("option", o, MaxOptionLength)
		if err != nil {
			return nil, fmt.Errorf("option %d: %w", i+1, err)
		}
		if slices.Contains(options, option) {
			return nil, card.Invalid("option %d repeats another option", i+1)
		}
		options = append(options, option)
	}
	value, err := stringDefault(f.Default, typeChoice)
	if err != nil {
		return nil, err
	}
	if value != "" && !slices.Contains(options, value) {
		return nil, card.Invalid("the default is none of the options")
	}
	return &hubloov1.FormField_Choice{Choice: &hubloov1.FormChoiceField{Options: options, DefaultValue: value}}, nil
}

func toggleField(f field) (*hubloov1.FormField_Toggle, error) {
	var on bool
	if given(f.Default) && json.Unmarshal(f.Default, &on) != nil {
		return nil, card.Invalid("the default of a toggle is true or false")
	}
	return &hubloov1.FormField_Toggle{Toggle: &hubloov1.FormToggleField{DefaultValue: on}}, nil
}

func numberField(f field) (*hubloov1.FormField_Number, error) {
	built := &hubloov1.FormNumberField{Min: f.Min, Max: f.Max, Integer: f.Integer}
	for _, bound := range []struct {
		name  string
		value *float64
	}{{"min", f.Min}, {"max", f.Max}} {
		if bound.value == nil {
			continue
		}
		if err := checkNumber(bound.name, *bound.value, f.Integer); err != nil {
			return nil, err
		}
	}
	if f.Min != nil && f.Max != nil && *f.Min > *f.Max {
		return nil, card.Invalid("the min is more than the max")
	}
	if given(f.Default) {
		var value float64
		if json.Unmarshal(f.Default, &value) != nil {
			return nil, card.Invalid("the default of a number field is a number")
		}
		if err := checkNumber("default", value, f.Integer); err != nil {
			return nil, err
		}
		if !within(value, built) {
			return nil, card.Invalid("the default lies outside the min and the max")
		}
		built.DefaultValue = &value
	}
	return &hubloov1.FormField_Number{Number: built}, nil
}

// given tells whether the agent gave a default: an absent one and null are none.
func given(raw json.RawMessage) bool {
	return len(raw) > 0 && string(raw) != "null"
}

// stringDefault returns the default of a field whose value is a text, trimmed; empty for none.
func stringDefault(raw json.RawMessage, fieldType string) (string, error) {
	if !given(raw) {
		return "", nil
	}
	var value string
	if json.Unmarshal(raw, &value) != nil {
		return "", card.Invalid("the default of a %s field is a string", fieldType)
	}
	return strings.TrimSpace(value), nil
}

// checkNumber refuses the number the property name of a number field gives when no field holds it.
func checkNumber(name string, n float64, integer bool) error {
	switch {
	case !finite(n):
		return card.Invalid("the %s lies beyond %s and %s", name, formatNumber(-MaxNumber), formatNumber(MaxNumber))
	case integer && !whole(n):
		return card.Invalid("the %s of a whole number is whole", name)
	}
	return nil
}

// finite tells whether n is a number, no larger than MaxNumber.
func finite(n float64) bool {
	return !math.IsNaN(n) && !math.IsInf(n, 0) && math.Abs(n) <= MaxNumber
}

// whole tells whether n has no fraction.
func whole(n float64) bool {
	return n == math.Trunc(n)
}

// within tells whether n lies between the bounds of the number field f.
func within(n float64, f *hubloov1.FormNumberField) bool {
	return (f.Min == nil || n >= f.GetMin()) && (f.Max == nil || n <= f.GetMax())
}

// formatNumber writes n as the agent wrote it: 3, 0.5, 1000000000000000.
func formatNumber(n float64) string {
	return strconv.FormatFloat(n, 'f', -1, 64)
}

// fallbackLine is the line of the fallback text of a field: its label, the value it starts with
// and, for a choice, its options.
func fallbackLine(f *hubloov1.FormField) string {
	var value, options string
	switch kind := f.GetKind().(type) {
	case *hubloov1.FormField_Text:
		value = kind.Text.GetDefaultValue()
	case *hubloov1.FormField_Choice:
		value = kind.Choice.GetDefaultValue()
		options = " (" + strings.Join(kind.Choice.GetOptions(), ", ") + ")"
	case *hubloov1.FormField_Toggle:
		value = "off"
		if kind.Toggle.GetDefaultValue() {
			value = "on"
		}
	case *hubloov1.FormField_Number:
		if kind.Number.DefaultValue != nil {
			value = formatNumber(kind.Number.GetDefaultValue())
		}
	}
	line := f.GetLabel() + options
	if value != "" {
		line += ": " + strings.ReplaceAll(value, "\n", " ")
	}
	return line
}
