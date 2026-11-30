package builtin_test

import (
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
		fx.Populate(&registry),
	)
	app.RequireStart().RequireStop()

	definitions, err := agenttools.Definitions(registry)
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

func TestCompleteSessionCompletesTheSessionWithTheSummary(t *testing.T) {
	updater := mocks.NewSessionUpdater(t)
	updater.EXPECT().Complete(mock.Anything, "usr_1", "ses_1", "Fixed the login.").Return(nil)

	res, err := builtin.NewCompleteSession(updater).Call(t.Context(), invocation(`{"summary":" Fixed the login. "}`))

	require.NoError(t, err)
	assert.False(t, res.IsError)
	assert.NotEmpty(t, res.Output)
}

func TestCompleteSessionRefusesAnInvalidSummary(t *testing.T) {
	cases := map[string]string{
		"empty":     `{"summary":""}`,
		"too long":  `{"summary":"` + strings.Repeat("a", builtin.MaxSummaryLength+1) + `"}`,
		"malformed": `{"summary":"a","extra":1}`,
	}
	for name, input := range cases {
		t.Run(name, func(t *testing.T) {
			_, err := builtin.NewCompleteSession(mocks.NewSessionUpdater(t)).Call(t.Context(), invocation(input))

			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
		})
	}
}

func TestCompleteSessionFailsWhenTheUpdaterFails(t *testing.T) {
	updater := mocks.NewSessionUpdater(t)
	updater.EXPECT().Complete(mock.Anything, "usr_1", "ses_1", "Done.").Return(errors.New("locked"))

	_, err := builtin.NewCompleteSession(updater).Call(t.Context(), invocation(`{"summary":"Done."}`))

	require.ErrorContains(t, err, "locked")
}
