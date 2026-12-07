// Package approval is the card of the tool request_approval: an action the agent asks the user to
// approve before it takes it. It is the reference of an element that asks: an Asking whose Reply
// checks the answer and tells the agent what the user decided.
package approval

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool request_approval in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-approval", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxActionLength is the most characters the action holds.
	MaxActionLength = 120
	// MaxDetails is the most details an approval holds.
	MaxDetails = 8
	// MaxDetailTextLength is the most characters the label or the value of a detail holds.
	MaxDetailTextLength = 200
	// MaxCommandLength is the most characters the command holds.
	MaxCommandLength = 2000
	// MaxConfirmLabelLength is the most characters the text of the approving button holds.
	MaxConfirmLabelLength = 40
)

// New returns the tool request_approval, which asks through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives request_approval.
type input struct {
	Action       string   `json:"action"`
	Details      []detail `json:"details"`
	Command      string   `json:"command"`
	Destructive  bool     `json:"destructive"`
	ConfirmLabel string   `json:"confirm_label"`
}

// detail is one fact of the input.
type detail struct {
	Label string `json:"label"`
	Value string `json:"value"`
	Mono  bool   `json:"mono"`
}

// kind is the Kind of the cards of request_approval.
type kind struct{}

var (
	_ card.Kind[input]   = kind{}
	_ card.Asking[input] = kind{}
)

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "request_approval",
		Description: "Asks the user to approve an action before you take it, with a card that names the " +
			"action, the facts to decide on and the command it runs, and waits for the answer. Use it " +
			"before what is hard to undo or reaches beyond the worksite: deleting data, pushing, " +
			"deploying, spending. Set destructive when the action cannot be undone. Take the action " +
			"only once the user approved.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"action":{"type":"string","description":"The action to approve, in a few words, such as Delete the staging database.","minLength":1,"maxLength":120},` +
			`"details":{"type":"array","description":"The facts the user needs to decide, in the order to show them.","maxItems":8,` +
			`"items":{"type":"object","properties":{` +
			`"label":{"type":"string","minLength":1,"maxLength":200},` +
			`"value":{"type":"string","minLength":1,"maxLength":200},` +
			`"mono":{"type":"boolean","description":"Draw the value in a monospaced font, as a path or an identifier."}},` +
			`"required":["label","value"],"additionalProperties":false}},` +
			`"command":{"type":"string","description":"The command the action runs, when it runs one.","maxLength":2000},` +
			`"destructive":{"type":"boolean","description":"Whether the action cannot be undone."},` +
			`"confirm_label":{"type":"string","description":"The text of the approving button, such as Delete database; required when destructive.","maxLength":40}},` +
			`"required":["action"],"additionalProperties":false}`),
	}
}

func (kind) Build(_ context.Context, _ card.Site, in input) (card.Draft, error) {
	action, err := required("action", in.Action, MaxActionLength)
	if err != nil {
		return card.Draft{}, err
	}
	confirm := strings.TrimSpace(in.ConfirmLabel)
	switch {
	case !text.Fits(confirm, MaxConfirmLabelLength):
		return card.Draft{}, invalid("the confirm_label has more than %d characters", MaxConfirmLabelLength)
	case in.Destructive && confirm == "":
		return card.Draft{}, invalid("a destructive action needs a confirm_label naming it, such as Delete database")
	case !text.Fits(in.Command, MaxCommandLength):
		return card.Draft{}, invalid("the command has more than %d characters", MaxCommandLength)
	case len(in.Details) > MaxDetails:
		return card.Draft{}, invalid("an approval holds at most %d details, not %d", MaxDetails, len(in.Details))
	}
	details := make([]*hubloov1.ApprovalDetail, 0, len(in.Details))
	lines := []string{action}
	for _, d := range in.Details {
		label, err := required("detail label", d.Label, MaxDetailTextLength)
		if err != nil {
			return card.Draft{}, err
		}
		value, err := required("detail value", d.Value, MaxDetailTextLength)
		if err != nil {
			return card.Draft{}, err
		}
		details = append(details, &hubloov1.ApprovalDetail{Label: label, Value: value, Mono: d.Mono})
		lines = append(lines, label+": "+value)
	}
	if command := strings.TrimSpace(in.Command); command != "" {
		lines = append(lines, command)
	}
	symbol := "shield"
	if in.Destructive {
		symbol = "exclamationmark.triangle"
	}
	return card.Draft{
		Title:    action,
		Fallback: strings.Join(lines, "\n"),
		Symbol:   symbol,
		Body: card.Body{Approval: &hubloov1.ApprovalCard{
			Action:       action,
			Details:      details,
			Command:      strings.TrimSpace(in.Command),
			Destructive:  in.Destructive,
			ConfirmLabel: confirm,
		}},
	}, nil
}

// Reply accepts the approval of the user, the one answer the card offers, and tells the agent it
// may go ahead.
func (kind) Reply(_ context.Context, c *hubloov1.Card, a *hubloov1.CardAnswer) (string, error) {
	if _, ok := a.GetAnswer().(*hubloov1.CardAnswer_Approval); !ok {
		return "", fmt.Errorf("%w: an approval card takes an approval", card.ErrInvalidAnswer)
	}
	return "The user approved: " + c.GetTitle(), nil
}

// required trims value and checks it holds 1 to maxLength characters.
func required(field, value string, maxLength int) (string, error) {
	trimmed := strings.TrimSpace(value)
	switch {
	case trimmed == "":
		return "", invalid("the %s is empty", field)
	case !text.Fits(trimmed, maxLength):
		return "", invalid("the %s has more than %d characters", field, maxLength)
	}
	return trimmed, nil
}

// invalid is an error the agent reads to fix its input.
func invalid(format string, args ...any) error {
	return fmt.Errorf("%w: %s", agenttools.ErrInvalidInput, fmt.Sprintf(format, args...))
}
