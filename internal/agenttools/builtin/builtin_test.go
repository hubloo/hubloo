package builtin_test

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/agenttools/builtin"
	"github.com/hubloo/hubloo/internal/agenttools/builtin/mocks"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	cardmocks "github.com/hubloo/hubloo/internal/card/mocks"
	"github.com/hubloo/hubloo/internal/card/summary"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

func invocation(input string) agenttools.Invocation {
	return agenttools.Invocation{UserID: "usr_1", SessionID: "ses_1", Input: json.RawMessage(input)}
}

func TestModuleProvidesTheBuiltinTools(t *testing.T) {
	var registry agenttools.Registry
	app := fxtest.New(t,
		agenttools.Module,
		builtin.Module,
		fx.Supply(fx.Annotate(mocks.NewSessionUpdater(t), fx.As(new(builtin.SessionUpdater)))),
		fx.Supply(fx.Annotate(cardmocks.NewCards(t), fx.As(new(card.Cards)))),
		fx.Populate(&registry),
	)
	app.RequireStart().RequireStop()

	definitions, err := agenttools.Definitions(registry.Tools(hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED))
	require.NoError(t, err)
	require.Len(t, definitions, 2)
	assert.Equal(t, "complete_session", definitions[0].GetName())
	assert.Equal(t, "set_title", definitions[1].GetName())
	for _, d := range definitions {
		assert.NotEmpty(t, d.GetDescription())
		var schema map[string]any
		require.NoError(t, json.Unmarshal([]byte(d.GetInputSchemaJson()), &schema))
		assert.Equal(t, "object", schema["type"])
	}
}

func TestSetTitleRenamesTheSessionWithTheTrimmedTitle(t *testing.T) {
	updater := mocks.NewSessionUpdater(t)
	updater.EXPECT().SetTitle(mock.Anything, "usr_1", "ses_1", "Fix the login").Return(nil)

	res, err := builtin.NewSetTitle(updater).Call(t.Context(), invocation(`{"title":"  Fix the login \n"}`))

	require.NoError(t, err)
	assert.False(t, res.IsError)
	assert.NotEmpty(t, res.Output)
}

func TestSetTitleRefusesAnInvalidTitle(t *testing.T) {
	cases := map[string]string{
		"empty":     `{"title":"   "}`,
		"malformed": `{"title":true}`,
	}
	for name, input := range cases {
		t.Run(name, func(t *testing.T) {
			_, err := builtin.NewSetTitle(mocks.NewSessionUpdater(t)).Call(t.Context(), invocation(input))

			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
		})
	}
}

func TestSetTitleAcceptsTheLongestTitle(t *testing.T) {
	title := strings.Repeat("é", builtin.MaxTitleLength)
	updater := mocks.NewSessionUpdater(t)
	updater.EXPECT().SetTitle(mock.Anything, "usr_1", "ses_1", title).Return(nil)

	_, err := builtin.NewSetTitle(updater).Call(t.Context(), invocation(`{"title":"`+title+`"}`))

	require.NoError(t, err)
}

func TestSetTitleCutsATitleTooLong(t *testing.T) {
	title := strings.Repeat("é", builtin.MaxTitleLength-2) + " word"
	updater := mocks.NewSessionUpdater(t)
	updater.EXPECT().SetTitle(mock.Anything, "usr_1", "ses_1", strings.Repeat("é", builtin.MaxTitleLength-2)+"…").Return(nil)

	_, err := builtin.NewSetTitle(updater).Call(t.Context(), invocation(`{"title":"`+title+`"}`))

	require.NoError(t, err)
}

// family is one character of seven code points.
const family = "\U0001F468\u200D\U0001F469\u200D\U0001F467\u200D\U0001F466"

func TestSetTitleCountsAndCutsTheCharactersAReaderSees(t *testing.T) {
	fits := strings.Repeat(family, builtin.MaxTitleLength)
	long := "ab" + strings.Repeat(family, builtin.MaxTitleLength)
	updater := mocks.NewSessionUpdater(t)
	updater.EXPECT().SetTitle(mock.Anything, "usr_1", "ses_1", fits).Return(nil).Once()
	updater.EXPECT().SetTitle(mock.Anything, "usr_1", "ses_1", "ab"+strings.Repeat(family, builtin.MaxTitleLength-3)+"…").Return(nil).Once()

	_, err := builtin.NewSetTitle(updater).Call(t.Context(), invocation(`{"title":"`+fits+`"}`))
	require.NoError(t, err)
	_, err = builtin.NewSetTitle(updater).Call(t.Context(), invocation(`{"title":"`+long+`"}`))
	require.NoError(t, err)
}

func TestSetTitleFailsWhenTheUpdaterFails(t *testing.T) {
	updater := mocks.NewSessionUpdater(t)
	updater.EXPECT().SetTitle(mock.Anything, "usr_1", "ses_1", "Title").Return(errors.New("locked"))

	_, err := builtin.NewSetTitle(updater).Call(t.Context(), invocation(`{"title":"Title"}`))

	require.ErrorContains(t, err, "locked")
	require.NotErrorIs(t, err, agenttools.ErrInvalidInput)
}

// cards returns Cards over site that show the cards of the calls, recording their drafts in shown.
func cards(t *testing.T, site card.Site, shown *[]card.Draft) *cardmocks.Cards {
	t.Helper()
	c := cardmocks.NewCards(t)
	c.EXPECT().Site(mock.Anything, mock.Anything).Return(site, nil).Maybe()
	c.EXPECT().Show(mock.Anything, mock.Anything, mock.Anything).RunAndReturn(
		func(_ context.Context, _ agenttools.Invocation, d card.Draft) (*hubloov1.Card, error) {
			*shown = append(*shown, d)
			return d.Card()
		}).Maybe()
	return c
}

func TestCompleteSessionCompletesTheSessionWithTheSummaryAndShowsItsCard(t *testing.T) {
	var shown []card.Draft
	updater := mocks.NewSessionUpdater(t)
	updater.EXPECT().Complete(mock.Anything, "usr_1", "ses_1", "Fixed the login.").Return(nil)
	tool := builtin.NewCompleteSession(updater, cards(t, &kindtest.FakeSite{}, &shown))

	res, err := tool.Call(t.Context(), invocation(`{"summary":" Fixed the login. "}`))

	require.NoError(t, err)
	assert.False(t, res.IsError)
	assert.Equal(t, "The session is complete.", res.Output)
	require.Len(t, shown, 1)
	assert.Equal(t, summary.Title, shown[0].Title)
	assert.Equal(t, "Fixed the login.", shown[0].Body.Summary.GetSummary())
}

func TestCompleteSessionTakesTheInputOfTheSummaryCard(t *testing.T) {
	tool := builtin.NewCompleteSession(mocks.NewSessionUpdater(t), cardmocks.NewCards(t))
	cardTool := summary.NewCard(cardmocks.NewCards(t))

	assert.Equal(t, "complete_session", tool.Name())
	assert.Equal(t, cardTool.Description(), tool.Description())
	assert.JSONEq(t, string(cardTool.InputSchema()), string(tool.InputSchema()))
	_, waits := tool.(agenttools.Waiting)
	assert.False(t, waits, "complete_session waits for nobody")
}

func TestCompleteSessionShowsTheEnrichedSummaryCard(t *testing.T) {
	var shown []card.Draft
	site := &kindtest.FakeSite{
		Files:   map[string][]byte{"shots/login.png": []byte("png")},
		Changes: []card.FileChange{{Path: "login.go", Status: "modified", Added: 12, Removed: 3}},
	}
	updater := mocks.NewSessionUpdater(t)
	updater.EXPECT().Complete(mock.Anything, "usr_1", "ses_1", "Fixed the login.").Return(nil)
	tool := builtin.NewCompleteSession(updater, cards(t, site, &shown))

	_, err := tool.Call(t.Context(), invocation(`{"summary":"Fixed the login.","tests":{"passed":40},`+
		`"pull_request":"https://github.com/acme/app/pull/431","images":[{"path":"shots/login.png"}],`+
		`"follow_ups":["Watch the error rate"]}`))

	require.NoError(t, err)
	require.Len(t, shown, 1)
	body := shown[0].Body.Summary
	assert.Equal(t, int32(1), body.GetChanges().GetFiles())
	assert.Equal(t, int32(40), body.GetTests().GetPassed())
	assert.Equal(t, "#431", body.GetPullRequest().GetLabel())
	assert.Len(t, body.GetImages(), 1)
	assert.Equal(t, []string{"Watch the error rate"}, body.GetFollowUps())
}

func TestCompleteSessionRefusesAnInvalidInputWithoutCompletingNorShowing(t *testing.T) {
	cases := map[string]string{
		"empty":         `{"summary":""}`,
		"too long":      `{"summary":"` + strings.Repeat("a", summary.MaxSummaryLength+1) + `"}`,
		"malformed":     `{"summary":"a","extra":1}`,
		"missing image": `{"summary":"a","images":[{"path":"missing.png"}]}`,
	}
	for name, input := range cases {
		t.Run(name, func(t *testing.T) {
			var shown []card.Draft
			tool := builtin.NewCompleteSession(mocks.NewSessionUpdater(t), cards(t, &kindtest.FakeSite{}, &shown))

			_, err := tool.Call(t.Context(), invocation(input))

			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
			assert.Empty(t, shown, "a card shown for a call refused")
		})
	}
}

func TestCompleteSessionFailsWhenTheUpdaterFailsAndShowsNoCard(t *testing.T) {
	var shown []card.Draft
	updater := mocks.NewSessionUpdater(t)
	updater.EXPECT().Complete(mock.Anything, "usr_1", "ses_1", "Done.").Return(errors.New("locked"))
	tool := builtin.NewCompleteSession(updater, cards(t, &kindtest.FakeSite{}, &shown))

	_, err := tool.Call(t.Context(), invocation(`{"summary":"Done."}`))

	require.ErrorContains(t, err, "locked")
	require.NotErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Empty(t, shown)
}

func TestCompleteSessionFailsWhenItsCardIsNotShown(t *testing.T) {
	updater := mocks.NewSessionUpdater(t)
	updater.EXPECT().Complete(mock.Anything, "usr_1", "ses_1", "Done.").Return(nil)
	c := cardmocks.NewCards(t)
	c.EXPECT().Site(mock.Anything, mock.Anything).Return(&kindtest.FakeSite{}, nil)
	c.EXPECT().Show(mock.Anything, mock.Anything, mock.Anything).Return(nil, errors.New("disk full"))

	_, err := builtin.NewCompleteSession(updater, c).Call(t.Context(), invocation(`{"summary":"Done."}`))

	require.ErrorContains(t, err, "disk full")
}
