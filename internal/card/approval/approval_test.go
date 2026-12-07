package approval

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

func approved() *hubloov1.CardAnswer {
	return &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Approval{Approval: &hubloov1.ApprovalAnswer{}}}
}

func TestTheApprovalKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Ask(t, card.Asking[input](kind{}), kindtest.AskCase[input]{
		Case: kindtest.Case[input]{
			Valid: json.RawMessage(`{"action":"Delete the staging database","destructive":true,` +
				`"verb":"delete","command":"dropdb staging",` +
				`"details":[{"label":"Host","value":"db-1.internal","mono":true},{"label":"Size","value":"12 GB"}]}`),
			Invalid: []json.RawMessage{
				json.RawMessage(`{}`),
				json.RawMessage(`{"action":"` + strings.Repeat("a", 121) + `"}`),
				json.RawMessage(`{"action":"Delete","verb":"Cancel"}`),
				json.RawMessage(`{"action":"Delete","confirm_label":"Delete database"}`),
				json.RawMessage(`{"action":"Run","command":"` + strings.Repeat("a", 2001) + `"}`),
				json.RawMessage(`{"action":"Run","details":[` +
					strings.Repeat(`{"label":"a","value":"b"},`, 8) + `{"label":"a","value":"b"}]}`),
				json.RawMessage(`{"action":"Run","details":[{"label":"","value":"b"}]}`),
				json.RawMessage(`{"action":"Run","details":[{"label":"a","value":""}]}`),
				json.RawMessage(`{"action":"Run","color":"red"}`),
			},
			Body: func(d card.Draft) bool {
				a := d.Body.Approval
				return a != nil && a.GetDestructive() && len(a.GetDetails()) == 2 && a.GetDetails()[0].GetMono() &&
					a.GetCommand() == "dropdb staging" && a.GetVerb() == hubloov1.ApprovalVerb_APPROVAL_VERB_DELETE
			},
		},
		Answer: approved(),
		Wrong:  &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Choice{Choice: &hubloov1.ChoiceAnswer{}}},
	})
}

func TestTheApprovalAsksAboutItsAction(t *testing.T) {
	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, input{Action: "Push to main"})
	require.NoError(t, err)
	assert.Equal(t, "Push to main", d.Title)
	assert.Equal(t, "shield", d.Symbol)
	assert.Contains(t, d.Fallback, "Push to main")

	d, err = kind{}.Build(t.Context(), &kindtest.FakeSite{}, input{Action: "Wipe", Destructive: true, Verb: "delete"})
	require.NoError(t, err)
	assert.Equal(t, "exclamationmark.triangle", d.Symbol)
}

func TestTheAgentReadsWhatWasApproved(t *testing.T) {
	out, err := kind{}.Reply(t.Context(), &hubloov1.Card{Title: "Push to main"}, approved())

	require.NoError(t, err)
	assert.Equal(t, "The user approved: Push to main", out)
}

func TestABadDetailIsNamedByItsPlace(t *testing.T) {
	in := input{Action: "Run", Details: []detail{{Label: "a", Value: "b"}, {Label: "c"}}}

	_, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "detail 2")
}

func TestTheCommandIsStoredTrimmed(t *testing.T) {
	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, input{Action: "Run", Command: "  make test\n"})

	require.NoError(t, err)
	assert.Equal(t, "make test", d.Body.Approval.GetCommand())
}

func TestTheVerbIsOneTheAppWords(t *testing.T) {
	for name, want := range map[string]hubloov1.ApprovalVerb{
		"":           hubloov1.ApprovalVerb_APPROVAL_VERB_UNSPECIFIED,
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
	} {
		t.Run(name, func(t *testing.T) {
			d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, input{Action: "Run", Verb: name})

			require.NoError(t, err)
			assert.Equal(t, want, d.Body.Approval.GetVerb())
		})
	}
}

func TestAnUnknownVerbIsRefusedWithoutQuotingIt(t *testing.T) {
	for _, verb := range []string{"cancel", "Delete", "Can-cel", "St0p", "supprimer", "force push"} {
		t.Run(verb, func(t *testing.T) {
			_, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, input{Action: "Run", Verb: verb})

			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
			assert.NotContains(t, err.Error(), verb)
		})
	}
}

func TestTheFallbackNamesTheVerbInEnglish(t *testing.T) {
	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, input{Action: "Push", Verb: "force_push"})

	require.NoError(t, err)
	assert.Contains(t, d.Fallback, "force push")
}
