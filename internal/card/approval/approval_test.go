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
				`"confirm_label":"Delete database","command":"dropdb staging",` +
				`"details":[{"label":"Host","value":"db-1.internal","mono":true},{"label":"Size","value":"12 GB"}]}`),
			Invalid: []json.RawMessage{
				json.RawMessage(`{}`),
				json.RawMessage(`{"action":"` + strings.Repeat("a", 121) + `"}`),
				json.RawMessage(`{"action":"Delete","destructive":true}`),
				json.RawMessage(`{"action":"Delete","confirm_label":"` + strings.Repeat("a", 25) + `"}`),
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
					a.GetCommand() == "dropdb staging" && a.GetConfirmLabel() == "Delete database"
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

	d, err = kind{}.Build(t.Context(), &kindtest.FakeSite{}, input{Action: "Wipe", Destructive: true, ConfirmLabel: "Wipe it"})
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

func TestTheConfirmLabelIsCheckedAsAnActionLabel(t *testing.T) {
	for label, ok := range map[string]bool{
		"Delete database":       true,
		"Cancel":                false,
		"Don't delete":          false,
		"\u0421ancel":           false,
		strings.Repeat("a", 25): false,
	} {
		t.Run(label, func(t *testing.T) {
			_, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, input{Action: "Run", ConfirmLabel: label})

			if ok {
				require.NoError(t, err)
				return
			}
			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
			assert.NotContains(t, err.Error(), label)
		})
	}
}
