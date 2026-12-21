// Package choice is the card of the tool ask_choice: a question the agent asks with a few options,
// which the user picks from. It is an Asking whose Reply checks the pick and tells the agent what
// the user chose.
package choice

import (
	"context"
	"encoding/json"
	"fmt"
	"path"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool ask_choice in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-choice", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxQuestionLength is the most characters the question holds.
	MaxQuestionLength = 200
	// MinOptions is the fewest options a choice holds.
	MinOptions = 2
	// MaxOptions is the most options a choice holds, one per key from 1 to 4.
	MaxOptions = 4
	// MaxLabelLength is the most characters the label of an option holds.
	MaxLabelLength = 80
	// MaxDetailLength is the most characters the detail of an option holds.
	MaxDetailLength = 300
	// MaxPreviewBytes is the most bytes the preview of an option weighs.
	MaxPreviewBytes = 10 << 20
	// MaxOtherLength is the most characters the answer the user writes in their own words holds.
	MaxOtherLength = 2000
)

// previewTypes are the media types of the images an option shows as its preview.
var previewTypes = map[string]bool{
	"image/png": true, "image/jpeg": true, "image/gif": true, "image/webp": true, "image/heic": true,
}

// previewExtensions are the extensions of the files of previewTypes, which Build checks before it
// copies a file: a copied file stays in the storage of the session, card or not.
var previewExtensions = map[string]bool{
	".png": true, ".jpg": true, ".jpeg": true, ".gif": true, ".webp": true, ".heic": true,
}

// New returns the tool ask_choice, which asks through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives ask_choice.
type input struct {
	Question   string   `json:"question"`
	Options    []option `json:"options"`
	Multiple   bool     `json:"multiple"`
	AllowOther bool     `json:"allow_other"`
}

// option is one option of the input.
type option struct {
	Label       string `json:"label"`
	Detail      string `json:"detail"`
	Recommended bool   `json:"recommended"`
	Preview     string `json:"preview"`
}

// kind is the Kind of the cards of ask_choice.
type kind struct{}

var (
	_ card.Kind[input]   = kind{}
	_ card.Asking[input] = kind{}
)

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "ask_choice",
		Description: "Asks the user a question with a card of 2 to 4 options and waits for the answer: the " +
			"option they pick, several when multiple is set, or their own words when allow_other is set. " +
			"Use it when the user must decide between a few clear alternatives, such as two designs, two " +
			"architectures or which checks to run, rather than asking in prose. Mark the option you " +
			"recommend, and give every option a preview image when the options are visual. The options " +
			"answer the question: never use it to ask whether you may take an action, which the permission " +
			"mode of the session settles. The user may dismiss the card, which declines it.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"question":{"type":"string","description":"The question, a short sentence, such as Where should the views be stored?","minLength":1,"maxLength":200},` +
			`"options":{"type":"array","description":"The options, in the order to show them, numbered from 1.","minItems":2,"maxItems":4,` +
			`"items":{"type":"object","properties":{` +
			`"label":{"type":"string","description":"The answer, in a few words.","minLength":1,"maxLength":80},` +
			`"detail":{"type":"string","description":"What picking it means, in a sentence or two.","maxLength":300},` +
			`"recommended":{"type":"boolean","description":"Whether you recommend it: one option at most, unless multiple is set."},` +
			`"preview":{"type":"string","description":"The path of an image that shows the option, relative to the ` +
			`worksite: PNG, JPEG, GIF, WebP or HEIC, 10 MB at most. Give every option a preview, or none."}},` +
			`"required":["label"],"additionalProperties":false}},` +
			`"multiple":{"type":"boolean","description":"Whether the user may pick several options."},` +
			`"allow_other":{"type":"boolean","description":"Whether the user may also answer in their own words."}},` +
			`"required":["question","options"],"additionalProperties":false}`),
	}
}

func (kind) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	question, err := card.Required("question", in.Question, MaxQuestionLength)
	if err != nil {
		return card.Draft{}, err
	}
	if len(in.Options) < MinOptions || len(in.Options) > MaxOptions {
		return card.Draft{}, card.Invalid("a choice holds %d to %d options, not %d", MinOptions, MaxOptions, len(in.Options))
	}
	options := make([]*hubloov1.ChoiceOption, 0, len(in.Options))
	recommended, previews := 0, 0
	for i, o := range in.Options {
		built, err := buildOption(o)
		if err != nil {
			return card.Draft{}, fmt.Errorf("option %d: %w", i+1, err)
		}
		for j, before := range options {
			if strings.EqualFold(before.GetLabel(), built.GetLabel()) {
				return card.Draft{}, card.Invalid("options %d and %d have the same label", j+1, i+1)
			}
		}
		if built.GetRecommended() {
			recommended++
		}
		if strings.TrimSpace(o.Preview) != "" {
			previews++
		}
		options = append(options, built)
	}
	switch {
	case recommended > 1 && !in.Multiple:
		return card.Draft{}, card.Invalid("a choice of one option recommends one at most, not %d", recommended)
	case previews != 0 && previews != len(in.Options):
		return card.Draft{}, card.Invalid("%d of the %d options have a preview: give every option one, or none", previews, len(in.Options))
	}
	// The previews are copied once the rest of the input is checked, so that a refused input copies
	// nothing.
	var assets []*hubloov1.CardAsset
	if previews > 0 {
		for i, o := range in.Options {
			asset, err := preview(ctx, site, strings.TrimSpace(o.Preview))
			if err != nil {
				return card.Draft{}, fmt.Errorf("option %d: %w", i+1, err)
			}
			options[i].PreviewAssetId = asset.GetAssetId()
			assets = append(assets, asset)
		}
	}
	return card.Draft{
		Title:    question,
		Fallback: fallback(question, options, in.Multiple, in.AllowOther),
		Symbol:   "questionmark.circle",
		Body: card.Body{Choice: &hubloov1.ChoiceCard{
			Options:    options,
			Multiple:   in.Multiple,
			AllowOther: in.AllowOther,
		}},
		Assets: assets,
	}, nil
}

// buildOption checks o and makes its message, without its preview, which Build copies last.
func buildOption(o option) (*hubloov1.ChoiceOption, error) {
	label, err := card.Required("label", o.Label, MaxLabelLength)
	if err != nil {
		return nil, err
	}
	detail := strings.TrimSpace(o.Detail)
	if !text.Fits(detail, MaxDetailLength) {
		return nil, card.Invalid("the detail has more than %d characters", MaxDetailLength)
	}
	if p := strings.TrimSpace(o.Preview); p != "" && !previewExtensions[strings.ToLower(path.Ext(p))] {
		return nil, card.Invalid("the preview %q is not a PNG, JPEG, GIF, WebP or HEIC image", p)
	}
	return &hubloov1.ChoiceOption{Label: label, Detail: detail, Recommended: o.Recommended}, nil
}

// preview copies the image at p, the preview of an option, and refuses a file that is not one.
func preview(ctx context.Context, site card.Site, p string) (*hubloov1.CardAsset, error) {
	asset, err := site.Asset(ctx, p, MaxPreviewBytes)
	if err != nil {
		return nil, fmt.Errorf("the preview %q: %w", p, err)
	}
	if !previewTypes[asset.GetMediaType()] {
		return nil, card.Invalid("the preview %q is not a PNG, JPEG, GIF, WebP or HEIC image", p)
	}
	return asset, nil
}

// fallback is the plain text of the card: the question, then the options numbered as the keys that
// pick them, then what else the card takes.
func fallback(question string, options []*hubloov1.ChoiceOption, multiple, allowOther bool) string {
	lines := []string{question}
	for i, o := range options {
		line := fmt.Sprintf("%d. %s", i+1, o.GetLabel())
		if o.GetRecommended() {
			line += " (recommended)"
		}
		if o.GetDetail() != "" {
			line += ": " + o.GetDetail()
		}
		lines = append(lines, line)
	}
	if multiple {
		lines = append(lines, "Several options may be picked.")
	}
	if allowOther {
		lines = append(lines, "The user may also answer in their own words.")
	}
	return strings.Join(lines, "\n")
}

// Reply checks the pick of the user against the options of the card, and tells the agent the
// labels of the options picked, in the order of the card, and the words the user wrote.
func (kind) Reply(_ context.Context, c *hubloov1.Card, a *hubloov1.CardAnswer) (string, error) {
	answer, ok := a.GetAnswer().(*hubloov1.CardAnswer_Choice)
	if !ok {
		return "", refused("a choice card takes a choice")
	}
	body := c.GetChoice()
	options := body.GetOptions()
	picked := make([]bool, len(options))
	count := 0
	for _, p := range answer.Choice.GetPicked() {
		switch {
		case p < 0 || int(p) >= len(options):
			return "", refused("a pick is none of the options of the card")
		case picked[p]:
			return "", refused("an option is picked twice")
		}
		picked[p] = true
		count++
	}
	other := strings.TrimSpace(answer.Choice.GetOther())
	answers := count
	if other != "" {
		answers++
	}
	switch {
	case other != "" && !body.GetAllowOther():
		return "", refused("the card takes no answer in the words of the user")
	case !text.Fits(other, MaxOtherLength):
		return "", refused(fmt.Sprintf("the answer in the words of the user has more than %d characters", MaxOtherLength))
	case answers == 0:
		return "", refused("the answer picks nothing")
	case answers > 1 && !body.GetMultiple():
		return "", refused("the card takes one answer")
	}
	labels := make([]string, 0, count)
	for i, o := range options {
		if picked[i] {
			labels = append(labels, o.GetLabel())
		}
	}
	var out string
	switch len(labels) {
	case 0:
		return "The user picked none of the options and answered in their own words: " + other, nil
	case 1:
		out = "The user chose: " + labels[0]
	default:
		out = "The user chose these options:\n- " + strings.Join(labels, "\n- ")
	}
	if other != "" {
		out += "\nThey added in their own words: " + other
	}
	return out, nil
}

// refused is the error of an answer the card refuses, which says why without quoting it.
func refused(why string) error {
	return fmt.Errorf("%w: %s", card.ErrInvalidAnswer, why)
}
