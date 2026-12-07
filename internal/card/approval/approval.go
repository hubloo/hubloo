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
)

// New returns the tool request_approval, which asks through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives request_approval.
type input struct {
	Action      string   `json:"action"`
	Details     []detail `json:"details"`
	Command     string   `json:"command"`
	Destructive bool     `json:"destructive"`
	Verb        string   `json:"verb"`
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
			`"verb":{"type":"string","description":"The verb of the button that approves, which the app words: ` +
			`approve when omitted. It is never text of yours.","enum":["approve","delete","deploy","publish","release",` +
			`"push","force_push","merge","run","send","overwrite","reset","restart","install","migrate","remove"]}},` +
			`"required":["action"],"additionalProperties":false}`),
	}
}

func (kind) Build(_ context.Context, _ card.Site, in input) (card.Draft, error) {
	action, err := card.Required("action", in.Action, MaxActionLength)
	if err != nil {
		return card.Draft{}, err
	}
	verb, err := parseVerb(in.Verb)
	if err != nil {
		return card.Draft{}, err
	}
	command := strings.TrimSpace(in.Command)
	switch {
	case !text.Fits(command, MaxCommandLength):
		return card.Draft{}, card.Invalid("the command has more than %d characters", MaxCommandLength)
	case len(in.Details) > MaxDetails:
		return card.Draft{}, card.Invalid("an approval holds at most %d details, not %d", MaxDetails, len(in.Details))
	}
	details := make([]*hubloov1.ApprovalDetail, 0, len(in.Details))
	lines := []string{action}
	for i, d := range in.Details {
		label, err := card.Required("label", d.Label, MaxDetailTextLength)
		if err != nil {
			return card.Draft{}, fmt.Errorf("detail %d: %w", i+1, err)
		}
		value, err := card.Required("value", d.Value, MaxDetailTextLength)
		if err != nil {
			return card.Draft{}, fmt.Errorf("detail %d: %w", i+1, err)
		}
		details = append(details, &hubloov1.ApprovalDetail{Label: label, Value: value, Mono: d.Mono})
		lines = append(lines, label+": "+value)
	}
	if command != "" {
		lines = append(lines, command)
	}
	if verb != hubloov1.ApprovalVerb_APPROVAL_VERB_UNSPECIFIED {
		lines = append(lines, "Approve with: "+strings.ToLower(strings.ReplaceAll(in.Verb, "_", " ")))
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
			Action:      action,
			Details:     details,
			Command:     command,
			Destructive: in.Destructive,
			Verb:        verb,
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

// verbs are the verbs the agent names, by the verb of the button they stand for. The app words
// them, so the text of the agent never labels the button that approves.
var verbs = map[string]hubloov1.ApprovalVerb{
	"approve":    hubloov1.ApprovalVerb_APPROVAL_VERB_UNSPECIFIED,
	"delete":     hubloov1.ApprovalVerb_APPROVAL_VERB_DELETE,
	"deploy":     hubloov1.ApprovalVerb_APPROVAL_VERB_DEPLOY,
	"publish":    hubloov1.ApprovalVerb_APPROVAL_VERB_PUBLISH,
	"release":    hubloov1.ApprovalVerb_APPROVAL_VERB_RELEASE,
	"push":       hubloov1.ApprovalVerb_APPROVAL_VERB_PUSH,
	"force_push": hubloov1.ApprovalVerb_APPROVAL_VERB_FORCE_PUSH,
	"merge":      hubloov1.ApprovalVerb_APPROVAL_VERB_MERGE,
	"run":        hubloov1.ApprovalVerb_APPROVAL_VERB_RUN,
	"send":       hubloov1.ApprovalVerb_APPROVAL_VERB_SEND,
	"overwrite":  hubloov1.ApprovalVerb_APPROVAL_VERB_OVERWRITE,
	"reset":      hubloov1.ApprovalVerb_APPROVAL_VERB_RESET,
	"restart":    hubloov1.ApprovalVerb_APPROVAL_VERB_RESTART,
	"install":    hubloov1.ApprovalVerb_APPROVAL_VERB_INSTALL,
	"migrate":    hubloov1.ApprovalVerb_APPROVAL_VERB_MIGRATE,
	"remove":     hubloov1.ApprovalVerb_APPROVAL_VERB_REMOVE,
}

// parseVerb returns the verb named by name, unspecified for an empty one or approve.
func parseVerb(name string) (hubloov1.ApprovalVerb, error) {
	if name == "" {
		return hubloov1.ApprovalVerb_APPROVAL_VERB_UNSPECIFIED, nil
	}
	verb, ok := verbs[name]
	if !ok {
		return 0, card.Invalid("the verb is not one the app words: use one of the verbs of the schema, or leave it out")
	}
	return verb, nil
}
