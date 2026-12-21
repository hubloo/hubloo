package choice

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	"github.com/hubloo/hubloo/internal/card/mocks"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// options returns the JSON of the options given, each a label.
func options(labels ...string) string {
	items := make([]string, len(labels))
	for i, l := range labels {
		items[i] = `{"label":"` + l + `"}`
	}
	return "[" + strings.Join(items, ",") + "]"
}

// asking returns the JSON of a question with the options given, in JSON.
func asking(options string) json.RawMessage {
	return json.RawMessage(`{"question":"Where should the views live?","options":` + options + `}`)
}

// picked is the answer that picks the options at the positions given and writes other.
func picked(other string, positions ...int32) *hubloov1.CardAnswer {
	return &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Choice{
		Choice: &hubloov1.ChoiceAnswer{Picked: positions, Other: other},
	}}
}

// choiceCard is a card of the labels given.
func choiceCard(multiple, allowOther bool, labels ...string) *hubloov1.Card {
	body := &hubloov1.ChoiceCard{Multiple: multiple, AllowOther: allowOther}
	for _, l := range labels {
		body.Options = append(body.Options, &hubloov1.ChoiceOption{Label: l})
	}
	return &hubloov1.Card{Title: "Where should the views live?", Body: &hubloov1.Card_Choice{Choice: body}}
}

func TestTheChoiceKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Ask(t, card.Asking[input](kind{}), kindtest.AskCase[input]{
		Case: kindtest.Case[input]{
			Valid: json.RawMessage(`{"question":"Which layout for the settings?","allow_other":true,"options":[` +
				`{"label":"A sidebar","detail":"As System Settings.","recommended":true,"preview":"shots/sidebar.png"},` +
				`{"label":"One column","detail":"Shorter, without navigation.","preview":"shots/column.jpg"}]}`),
			Invalid: []json.RawMessage{
				json.RawMessage(`{}`),
				json.RawMessage(`{"options":` + options("A", "B") + `}`),
				json.RawMessage(`{"question":"` + strings.Repeat("a", 201) + `","options":` + options("A", "B") + `}`),
				asking(options("A")),
				asking(options("A", "B", "C", "D", "E")),
				asking(options("A", "")),
				asking(options("A", strings.Repeat("b", 81))),
				asking(`[{"label":"A","detail":"` + strings.Repeat("d", 301) + `"},{"label":"B"}]`),
				asking(`[{"label":"A","recommended":true},{"label":"B","recommended":true}]`),
				asking(options("Keep it", "keep it ")),
				asking(`[{"label":"A","preview":"a.png"},{"label":"B"}]`),
				asking(`[{"label":"A","preview":"a.pdf"},{"label":"B","preview":"b.png"}]`),
				asking(`[{"label":"A","preview":"../a.png"},{"label":"B","preview":"b.png"}]`),
				asking(`[{"label":"A","preview":"big.png"},{"label":"B","preview":"b.png"}]`),
				json.RawMessage(`{"question":"Q","options":` + options("A", "B") + `,"default":1}`),
				json.RawMessage(`{"question":"Q","key":"q","options":` + options("A", "B") + `}`),
			},
			Body: func(d card.Draft) bool {
				c := d.Body.Choice
				return c != nil && len(c.GetOptions()) == 2 && c.GetAllowOther() && !c.GetMultiple() &&
					c.GetOptions()[0].GetRecommended() && c.GetOptions()[1].GetDetail() == "Shorter, without navigation." &&
					len(d.Assets) == 2 && c.GetOptions()[0].GetPreviewAssetId() == d.Assets[0].GetAssetId() &&
					c.GetOptions()[1].GetPreviewAssetId() == d.Assets[1].GetAssetId()
			},
			Site: &kindtest.FakeSite{Files: map[string][]byte{
				"shots/sidebar.png": []byte("png"),
				"shots/column.jpg":  []byte("jpeg"),
				"a.png":             []byte("png"),
				"b.png":             []byte("png"),
				"big.png":           make([]byte, MaxPreviewBytes+1),
			}},
		},
		Answer: picked("", 1),
		Wrong:  &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Approval{Approval: &hubloov1.ApprovalAnswer{}}},
	})
}

func TestTheChoiceAsksItsQuestion(t *testing.T) {
	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, input{
		Question: "  Where should the views live? ",
		Options:  []option{{Label: " In the events ", Detail: " They replay. "}, {Label: "A table"}},
	})

	require.NoError(t, err)
	assert.Equal(t, "Where should the views live?", d.Title)
	assert.Equal(t, "questionmark.circle", d.Symbol)
	assert.Empty(t, d.Assets)
	require.Len(t, d.Body.Choice.GetOptions(), 2)
	assert.Equal(t, "In the events", d.Body.Choice.GetOptions()[0].GetLabel())
	assert.Equal(t, "They replay.", d.Body.Choice.GetOptions()[0].GetDetail())
	assert.Empty(t, d.Body.Choice.GetOptions()[0].GetPreviewAssetId())
}

func TestTheFallbackNumbersTheOptionsAsTheKeys(t *testing.T) {
	d, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, input{
		Question: "Which checks?",
		Options: []option{
			{Label: "Lint", Recommended: true},
			{Label: "Tests", Detail: "All of them.", Recommended: true},
			{Label: "Drift"},
		},
		Multiple:   true,
		AllowOther: true,
	})

	require.NoError(t, err)
	assert.Equal(t, "Which checks?\n"+
		"1. Lint (recommended)\n"+
		"2. Tests (recommended): All of them.\n"+
		"3. Drift\n"+
		"Several options may be picked.\n"+
		"The user may also answer in their own words.", d.Fallback)
}

func TestAChoiceOfOneOptionRecommendsOneAtMost(t *testing.T) {
	in := input{Question: "Q", Options: []option{{Label: "A", Recommended: true}, {Label: "B", Recommended: true}}}

	_, err := kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)
	require.ErrorIs(t, err, agenttools.ErrInvalidInput)

	in.Multiple = true
	_, err = kind{}.Build(t.Context(), &kindtest.FakeSite{}, in)
	require.NoError(t, err)
}

func TestABadOptionIsNamedByItsPlace(t *testing.T) {
	for name, tc := range map[string]struct {
		options []option
		want    string
	}{
		"empty label":    {[]option{{Label: "A"}, {Label: " "}}, "option 2"},
		"long detail":    {[]option{{Label: "A"}, {Label: "B", Detail: strings.Repeat("d", 301)}}, "option 2"},
		"same label":     {[]option{{Label: "A"}, {Label: "B"}, {Label: "a"}}, "options 1 and 3"},
		"not an image":   {[]option{{Label: "A", Preview: "a.png"}, {Label: "B", Preview: "b.svg"}}, "option 2"},
		"missing a file": {[]option{{Label: "A", Preview: "a.png"}, {Label: "B", Preview: "gone.png"}}, "option 2"},
	} {
		t.Run(name, func(t *testing.T) {
			site := &kindtest.FakeSite{Files: map[string][]byte{"a.png": []byte("png"), "b.svg": []byte("<svg/>")}}

			_, err := kind{}.Build(t.Context(), site, input{Question: "Q", Options: tc.options})

			require.Error(t, err)
			assert.Contains(t, err.Error(), tc.want)
		})
	}
}

func TestARefusedInputCopiesNoPreview(t *testing.T) {
	// The mock fails the test on any call: none is expected.
	site := mocks.NewSite(t)

	_, err := kind{}.Build(t.Context(), site, input{Question: "Q", Options: []option{
		{Label: "A", Preview: "a.png"}, {Label: "B", Preview: "b.png", Detail: strings.Repeat("d", 301)},
	}})

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
}

func TestThePreviewsAreCopiedAtTheirCap(t *testing.T) {
	site := mocks.NewSite(t)
	site.EXPECT().Asset(mock.Anything, "a.png", int64(MaxPreviewBytes)).
		Return(&hubloov1.CardAsset{AssetId: "ast_a", MediaType: "image/png"}, nil).Once()
	site.EXPECT().Asset(mock.Anything, "b.webp", int64(MaxPreviewBytes)).
		Return(&hubloov1.CardAsset{AssetId: "ast_b", MediaType: "image/webp"}, nil).Once()

	d, err := kind{}.Build(t.Context(), site, input{Question: "Q", Options: []option{
		{Label: "A", Preview: " a.png "}, {Label: "B", Preview: "b.webp"},
	}})

	require.NoError(t, err)
	assert.Equal(t, "ast_a", d.Body.Choice.GetOptions()[0].GetPreviewAssetId())
	assert.Equal(t, "ast_b", d.Body.Choice.GetOptions()[1].GetPreviewAssetId())
	require.Len(t, d.Assets, 2)
	assert.Equal(t, "ast_b", d.Assets[1].GetAssetId())
}

func TestAPreviewWhoseContentIsNoImageIsRefused(t *testing.T) {
	site := mocks.NewSite(t)
	site.EXPECT().Asset(mock.Anything, "a.png", int64(MaxPreviewBytes)).
		Return(&hubloov1.CardAsset{AssetId: "ast_a", MediaType: "application/pdf"}, nil).Once()

	_, err := kind{}.Build(t.Context(), site, input{Question: "Q", Options: []option{
		{Label: "A", Preview: "a.png"}, {Label: "B", Preview: "b.png"},
	}})

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "option 1")
}

func TestTheAgentReadsWhatWasChosen(t *testing.T) {
	for name, tc := range map[string]struct {
		card   *hubloov1.Card
		answer *hubloov1.CardAnswer
		want   string
	}{
		"one option": {
			card:   choiceCard(false, false, "In the events", "A table"),
			answer: picked("", 1),
			want:   "The user chose: A table",
		},
		"several options, in the order of the card": {
			card:   choiceCard(true, false, "Lint", "Tests", "Drift"),
			answer: picked("", 2, 0),
			want:   "The user chose these options:\n- Lint\n- Drift",
		},
		"their own words": {
			card:   choiceCard(false, true, "Lint", "Tests"),
			answer: picked("  Neither, ask me later \n"),
			want:   "The user picked none of the options and answered in their own words: Neither, ask me later",
		},
		"options and their own words": {
			card:   choiceCard(true, true, "Lint", "Tests"),
			answer: picked("and the screenshots", 1),
			want:   "The user chose: Tests\nThey added in their own words: and the screenshots",
		},
	} {
		t.Run(name, func(t *testing.T) {
			out, err := kind{}.Reply(t.Context(), tc.card, tc.answer)

			require.NoError(t, err)
			assert.Equal(t, tc.want, out)
		})
	}
}

func TestAnAnswerTheCardDoesNotOfferIsRefusedWithoutQuotingIt(t *testing.T) {
	const secret = "my words 4242"
	for name, tc := range map[string]struct {
		card   *hubloov1.Card
		answer *hubloov1.CardAnswer
	}{
		"another kind":            {choiceCard(false, true, "A", "B"), &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Text{Text: secret}}},
		"no answer":               {choiceCard(false, true, "A", "B"), &hubloov1.CardAnswer{}},
		"a pick past the options": {choiceCard(false, true, "A", "B"), picked("", 2)},
		"a negative pick":         {choiceCard(false, true, "A", "B"), picked("", -1)},
		"a pick twice":            {choiceCard(true, true, "A", "B"), picked("", 1, 1)},
		"nothing":                 {choiceCard(true, true, "A", "B"), picked(" ")},
		"two of one":              {choiceCard(false, true, "A", "B"), picked("", 0, 1)},
		"a pick and words of one": {choiceCard(false, true, "A", "B"), picked(secret, 0)},
		"words it does not take":  {choiceCard(true, false, "A", "B"), picked(secret, 0)},
		"too many words":          {choiceCard(true, true, "A", "B"), picked(secret + strings.Repeat("w", MaxOtherLength))},
		"a card without options":  {&hubloov1.Card{}, picked("", 0)},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := kind{}.Reply(t.Context(), tc.card, tc.answer)

			require.ErrorIs(t, err, card.ErrInvalidAnswer)
			assert.NotContains(t, err.Error(), secret)
		})
	}
}

// TestTheDescriptionLeavesApprovalsToThePermissionMode keeps the agent from asking with a choice
// whether it may act: a session the user runs without permission prompts would still stop on it.
func TestTheDescriptionLeavesApprovalsToThePermissionMode(t *testing.T) {
	description := strings.Join(strings.Fields(kind{}.Tool().Description), " ")

	assert.NotContains(t, description, "request_approval")
	assert.Contains(t, description, "never use it to ask whether you may take an action, which the permission mode of the session settles")
}
