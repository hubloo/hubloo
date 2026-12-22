package card_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"reflect"
	"strconv"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

type input struct {
	Name string `json:"name"`
}

// toy is a kind that shows a timeline titled with the name of its input, or a card without body
// when bodiless. It first copies the files of copies, which its card holds.
type toy struct {
	err      error
	bodiless bool
	copies   []string
}

func (toy) Tool() card.Tool {
	return card.Tool{
		Name:        "show_toy",
		Description: "Shows a toy card.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{"name":{"type":"string"}}}`),
	}
}

func (k toy) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	assets, err := copyAll(ctx, site, k.copies)
	if err != nil {
		return card.Draft{}, err
	}
	if k.err != nil {
		return card.Draft{}, k.err
	}
	d := card.Draft{
		Key:      "toy",
		Title:    in.Name,
		Fallback: "A toy named " + in.Name + ".",
		Body:     card.Body{Timeline: &hubloov1.TimelineCard{}},
		Assets:   assets,
	}
	if k.bodiless {
		d.Body = card.Body{}
	}
	return d, nil
}

// copyAll copies the files at paths through site.
func copyAll(ctx context.Context, site card.Site, paths []string) ([]*hubloov1.CardAsset, error) {
	assets := make([]*hubloov1.CardAsset, 0, len(paths))
	for _, p := range paths {
		a, err := site.Asset(ctx, p, 0)
		if err != nil {
			return nil, err
		}
		assets = append(assets, a)
	}
	return assets, nil
}

// question is a kind that asks the user to approve the action its input names, or asks with a
// card without body when bodiless. It first copies the files of copies, which its card holds.
type question struct {
	key      string
	bodiless bool
	copies   []string
}

var _ card.Asking[input] = question{}

func (question) Tool() card.Tool {
	return card.Tool{
		Name:        "ask_toy",
		Description: "Asks with a toy card.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{"name":{"type":"string"}}}`),
	}
}

func (q question) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	assets, err := copyAll(ctx, site, q.copies)
	if err != nil {
		return card.Draft{}, err
	}
	d := card.Draft{
		Key:      q.key,
		Title:    in.Name,
		Fallback: "Approve " + in.Name + "?",
		Body:     card.Body{Approval: &hubloov1.ApprovalCard{Action: in.Name}},
		Assets:   assets,
	}
	if q.bodiless {
		d.Body = card.Body{}
	}
	return d, nil
}

func (question) Reply(_ context.Context, c *hubloov1.Card, a *hubloov1.CardAnswer) (string, error) {
	if a.GetApproval() == nil {
		return "", errors.New("the answer is not an approval")
	}
	return "The user approved " + c.GetApproval().GetAction() + ".", nil
}

// fakeCards records the cards the tools show and ask, and ends every question as ended says, or
// fails with err. It records the assets each call discards, and whether its context had ended.
type fakeCards struct {
	site      card.Site
	siteErr   error
	err       error
	shown     []card.Draft
	asked     []card.Draft
	check     func(*hubloov1.CardAnswer) error
	ended     *hubloov1.Card
	discarded [][]string
	ctxErrs   []error
}

func (f *fakeCards) Site(context.Context, agenttools.Invocation) (card.Site, error) {
	return f.site, f.siteErr
}

func (f *fakeCards) Show(_ context.Context, _ agenttools.Invocation, d card.Draft) (*hubloov1.Card, error) {
	f.shown = append(f.shown, d)
	if f.err != nil {
		return nil, f.err
	}
	c, err := d.Card()
	if err != nil {
		return nil, err
	}
	c.State = hubloov1.CardState_CARD_STATE_SHOWN
	return c, nil
}

func (f *fakeCards) Ask(
	_ context.Context, _ agenttools.Invocation, d card.Draft, check func(*hubloov1.CardAnswer) error,
) (*hubloov1.Card, error) {
	f.asked = append(f.asked, d)
	f.check = check
	return f.ended, f.err
}

func (f *fakeCards) Discard(ctx context.Context, _ agenttools.Invocation, assetIDs []string) {
	f.discarded = append(f.discarded, assetIDs)
	f.ctxErrs = append(f.ctxErrs, ctx.Err())
}

// ended is the card of the question that ended in state, with answer.
func ended(state hubloov1.CardState, answer *hubloov1.CardAnswer) *hubloov1.Card {
	return &hubloov1.Card{
		Title:  "deploy",
		State:  state,
		Answer: answer,
		Body:   &hubloov1.Card_Approval{Approval: &hubloov1.ApprovalCard{Action: "deploy"}},
	}
}

func approval() *hubloov1.CardAnswer {
	return &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Approval{Approval: &hubloov1.ApprovalAnswer{}}}
}

func call(t *testing.T, tool agenttools.Tool, input string) (agenttools.Result, error) {
	t.Helper()
	return tool.Call(t.Context(), agenttools.Invocation{UserID: "usr_1", SessionID: "ses_1", Input: json.RawMessage(input)})
}

func TestToolDescribesItselfAsItsKindSays(t *testing.T) {
	tool := card.AsTool[input](toy{}, &fakeCards{})

	assert.Equal(t, "show_toy", tool.Name())
	assert.Equal(t, "Shows a toy card.", tool.Description())
	assert.JSONEq(t, `{"type":"object","properties":{"name":{"type":"string"}}}`, string(tool.InputSchema()))
}

func TestShowToolShowsTheDraftAndSaysSo(t *testing.T) {
	cards := &fakeCards{}

	res, err := call(t, card.AsTool[input](toy{}, cards), `{"name":"release"}`)

	require.NoError(t, err)
	assert.Equal(t, agenttools.Result{Output: "The card is shown."}, res)
	require.Len(t, cards.shown, 1)
	assert.Equal(t, "toy", cards.shown[0].Key)
	assert.Equal(t, "release", cards.shown[0].Title)
	assert.Equal(t, "A toy named release.", cards.shown[0].Fallback)
	assert.NotNil(t, cards.shown[0].Body.Timeline)
	assert.Empty(t, cards.asked)
}

func TestShowToolRefusesUnknownFields(t *testing.T) {
	cards := &fakeCards{}

	_, err := call(t, card.AsTool[input](toy{}, cards), `{"name":"a","x":1}`)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Empty(t, cards.shown)
}

func TestToolsLetTheAgentReadTheErrorsOfTheSite(t *testing.T) {
	for _, siteErr := range []error{card.ErrOutsideSite, card.ErrAssetTooLarge, card.ErrUnsupportedMedia} {
		t.Run(siteErr.Error(), func(t *testing.T) {
			built := fmt.Errorf("read the image: %w", siteErr)
			_, err := call(t, card.AsTool[input](toy{err: built}, &fakeCards{}), `{"name":"a"}`)

			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
			require.ErrorIs(t, err, siteErr)

			_, err = call(t, card.AsTool[input](toy{}, &fakeCards{siteErr: siteErr}), `{"name":"a"}`)

			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
			require.ErrorIs(t, err, siteErr)
		})
	}
}

func TestToolsKeepTheirOtherFailuresFromTheAgent(t *testing.T) {
	failure := errors.New("database is locked")

	_, err := call(t, card.AsTool[input](toy{err: failure}, &fakeCards{}), `{"name":"a"}`)

	require.ErrorIs(t, err, failure)
	require.NotErrorIs(t, err, agenttools.ErrInvalidInput)

	for _, cards := range []*fakeCards{{siteErr: failure}, {err: failure}} {
		for _, tool := range []agenttools.Tool{card.AsTool[input](toy{}, cards), card.AsTool[input](question{}, cards)} {
			_, err = call(t, tool, `{"name":"a"}`)

			require.ErrorIs(t, err, failure, tool.Name())
			require.NotErrorIs(t, err, agenttools.ErrInvalidInput, tool.Name())
		}
	}
}

func TestToolsRefuseADraftWithoutBodyBeforeShowingIt(t *testing.T) {
	cards := &fakeCards{ended: ended(hubloov1.CardState_CARD_STATE_ANSWERED, approval())}

	for _, tool := range []agenttools.Tool{
		card.AsTool[input](toy{bodiless: true}, cards),
		card.AsTool[input](question{bodiless: true}, cards),
	} {
		_, err := call(t, tool, `{"name":"a"}`)

		require.Error(t, err, tool.Name())
		require.NotErrorIs(t, err, agenttools.ErrInvalidInput, tool.Name())
	}
	assert.Empty(t, cards.shown)
	assert.Empty(t, cards.asked)
}

func TestToolsPassOnTheInputErrorsOfTheKind(t *testing.T) {
	refused := fmt.Errorf("%w: the name is empty", agenttools.ErrInvalidInput)

	_, err := call(t, card.AsTool[input](toy{err: refused}, &fakeCards{}), `{"name":""}`)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Equal(t, refused.Error(), err.Error())
}

func TestAskToolReturnsTheReplyOfTheKind(t *testing.T) {
	cards := &fakeCards{ended: ended(hubloov1.CardState_CARD_STATE_ANSWERED, approval())}

	res, err := call(t, card.AsTool[input](question{}, cards), `{"name":"release"}`)

	require.NoError(t, err)
	assert.Equal(t, agenttools.Result{Output: "The user approved deploy."}, res, "the reply reads the card as it ended")
	require.Len(t, cards.asked, 1)
	assert.Equal(t, "release", cards.asked[0].Body.Approval.GetAction())
	assert.Empty(t, cards.shown)
	require.NoError(t, cards.check(approval()))
	require.Error(t, cards.check(&hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Choice{}}))
}

func TestAskToolReadsATypedAnswer(t *testing.T) {
	typed := &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Text{Text: "only on staging"}}
	cards := &fakeCards{ended: ended(hubloov1.CardState_CARD_STATE_ANSWERED, typed)}

	res, err := call(t, card.AsTool[input](question{}, cards), `{"name":"deploy"}`)

	require.NoError(t, err)
	assert.Equal(t, agenttools.Result{Output: "The user answered in their own words: only on staging"}, res)
}

func TestAskToolSaysADeclineAndItsReason(t *testing.T) {
	cases := map[string]struct {
		answer *hubloov1.CardAnswer
		want   string
	}{
		"with a reason":    {answer: &hubloov1.CardAnswer{Comment: "not now"}, want: "The user declined: not now"},
		"without a reason": {want: "The user declined."},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			cards := &fakeCards{ended: ended(hubloov1.CardState_CARD_STATE_DECLINED, c.answer)}

			res, err := call(t, card.AsTool[input](question{}, cards), `{"name":"deploy"}`)

			require.NoError(t, err)
			assert.Equal(t, agenttools.Result{Output: c.want}, res)
		})
	}
}

func TestAskToolSaysACancellation(t *testing.T) {
	for _, state := range []hubloov1.CardState{hubloov1.CardState_CARD_STATE_CANCELLED, hubloov1.CardState_CARD_STATE_LOST} {
		t.Run(state.String(), func(t *testing.T) {
			cards := &fakeCards{ended: ended(state, nil)}

			res, err := call(t, card.AsTool[input](question{}, cards), `{"name":"deploy"}`)

			require.NoError(t, err)
			assert.Equal(t, agenttools.Result{Output: "The question was cancelled."}, res)
		})
	}
}

func TestAskToolFailsOnACardThatDidNotEnd(t *testing.T) {
	for _, state := range []hubloov1.CardState{
		hubloov1.CardState_CARD_STATE_UNSPECIFIED,
		hubloov1.CardState_CARD_STATE_SHOWN,
		hubloov1.CardState_CARD_STATE_WAITING,
	} {
		cards := &fakeCards{ended: ended(state, nil)}

		_, err := call(t, card.AsTool[input](question{}, cards), `{"name":"deploy"}`)

		require.Error(t, err, state.String())
		require.NotErrorIs(t, err, agenttools.ErrInvalidInput, state.String())
	}
}

func TestAskToolFailsWhenTheKindRefusesTheAnswer(t *testing.T) {
	choice := &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Choice{Choice: &hubloov1.ChoiceAnswer{}}}
	cards := &fakeCards{ended: ended(hubloov1.CardState_CARD_STATE_ANSWERED, choice)}

	_, err := call(t, card.AsTool[input](question{}, cards), `{"name":"deploy"}`)

	require.Error(t, err)
	require.NotErrorIs(t, err, agenttools.ErrInvalidInput)
}

func TestAskToolRefusesAKey(t *testing.T) {
	cards := &fakeCards{ended: ended(hubloov1.CardState_CARD_STATE_ANSWERED, approval())}

	_, err := call(t, card.AsTool[input](question{key: "deploy"}, cards), `{"name":"deploy"}`)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Empty(t, cards.asked)
}

func TestAskToolWaitsForTheUser(t *testing.T) {
	registry, err := agenttools.NewRegistryOf(
		card.AsTool[input](toy{}, &fakeCards{}),
		card.AsTool[input](question{}, &fakeCards{}),
	)
	require.NoError(t, err)

	definitions, err := agenttools.Definitions(registry.Tools(hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED))

	require.NoError(t, err)
	waits := map[string]bool{}
	for _, d := range definitions {
		waits[d.GetName()] = d.GetWaitsForUser()
	}
	assert.Equal(t, map[string]bool{"ask_toy": true, "show_toy": false}, waits)
}

// shots is a worksite of two images.
func shots() *kindtest.FakeSite {
	return &kindtest.FakeSite{Files: map[string][]byte{"a.png": []byte("png a"), "b.png": []byte("png b")}}
}

func TestACardRefusedAfterTwoCopiesDiscardsBoth(t *testing.T) {
	both := []string{"a.png", "b.png"}
	refused := fmt.Errorf("%w: the name is empty", agenttools.ErrInvalidInput)
	answered := ended(hubloov1.CardState_CARD_STATE_ANSWERED, approval())
	cases := map[string]struct {
		kind  card.Kind[input]
		cards *fakeCards
	}{
		"the build refuses the input":  {toy{copies: both, err: refused}, &fakeCards{}},
		"the build fails":              {toy{copies: both, err: errors.New("locked")}, &fakeCards{}},
		"a third copy fails":           {toy{copies: []string{"a.png", "b.png", "c.png"}}, &fakeCards{}},
		"the draft has no body":        {toy{copies: both, bodiless: true}, &fakeCards{}},
		"the show fails":               {toy{copies: both}, &fakeCards{err: errors.New("disk full")}},
		"the question has no body":     {question{copies: both, bodiless: true}, &fakeCards{ended: answered}},
		"the question takes a key":     {question{copies: both, key: "k"}, &fakeCards{ended: answered}},
		"the question cannot be shown": {question{copies: both}, &fakeCards{err: errors.New("disk full")}},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			site := shots()
			c.cards.site = site

			_, err := call(t, card.AsTool(c.kind, c.cards), `{"name":"a"}`)

			require.Error(t, err)
			require.Len(t, site.Assets(), 2, "the kind copied both images")
			assert.Equal(t, [][]string{site.Assets()}, c.cards.discarded, "the assets of the call are discarded at once")
			assert.Equal(t, []error{nil}, c.cards.ctxErrs)
		})
	}
}

func TestACardShownKeepsItsAssets(t *testing.T) {
	both := []string{"a.png", "b.png"}
	answered := ended(hubloov1.CardState_CARD_STATE_ANSWERED, approval())
	cases := map[string]struct {
		kind  card.Kind[input]
		cards *fakeCards
	}{
		"shown":                       {toy{copies: both}, &fakeCards{}},
		"answered":                    {question{copies: both}, &fakeCards{ended: answered}},
		"cancelled":                   {question{copies: both}, &fakeCards{ended: ended(hubloov1.CardState_CARD_STATE_CANCELLED, nil)}},
		"asked, its end not recorded": {question{copies: both}, &fakeCards{ended: answered, err: errors.New("disk full")}},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			site := shots()
			c.cards.site = site

			_, _ = call(t, card.AsTool(c.kind, c.cards), `{"name":"a"}`)

			require.Len(t, site.Assets(), 2)
			assert.Empty(t, c.cards.discarded)
		})
	}
}

func TestACardRefusedWithoutCopiesDiscardsNothing(t *testing.T) {
	cards := &fakeCards{site: shots()}

	_, err := call(t, card.AsTool[input](toy{err: errors.New("locked")}, cards), `{"name":"a"}`)
	require.Error(t, err)
	_, err = call(t, card.AsTool[input](toy{copies: []string{"missing.png"}}, cards), `{"name":"a"}`)
	require.ErrorIs(t, err, agenttools.ErrInvalidInput)

	assert.Empty(t, cards.discarded)
}

func TestACallCancelledStillDiscardsItsAssets(t *testing.T) {
	site := shots()
	cards := &fakeCards{site: site, err: context.Canceled}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	_, err := card.AsTool[input](toy{copies: []string{"a.png"}}, cards).Call(ctx,
		agenttools.Invocation{UserID: "usr_1", SessionID: "ses_1", Input: json.RawMessage(`{"name":"a"}`)})

	require.ErrorIs(t, err, context.Canceled)
	assert.Equal(t, [][]string{site.Assets()}, cards.discarded)
	assert.Equal(t, []error{nil}, cards.ctxErrs, "the discard outlives the call")
}

func TestDraftMakesTheCardOfItsKind(t *testing.T) {
	actions := []*hubloov1.CardAction{{ActionId: "pause", Label: "Pause"}}
	assets := []*hubloov1.CardAsset{{AssetId: "ast_1", MediaType: "image/png"}}
	timeline := &hubloov1.TimelineCard{}
	d := card.Draft{
		Key: "deploys", Title: "Deploys", Fallback: "Two deploys.", Symbol: "clock",
		Body: card.Body{Timeline: timeline}, Actions: actions, Assets: assets,
	}

	c, err := d.Card()

	require.NoError(t, err)
	assert.Equal(t, "deploys", c.GetKey())
	assert.Equal(t, "Deploys", c.GetTitle())
	assert.Equal(t, "Two deploys.", c.GetFallbackText())
	assert.Equal(t, "clock", c.GetSymbol())
	assert.Same(t, timeline, c.GetTimeline())
	assert.Equal(t, actions, c.GetActions())
	assert.Equal(t, assets, c.GetAssets())
}

// TestBodyCoversEveryKindOfCard sets each field of Body in turn: the card holds that message in the
// case of its kind, and Body has one field per case of the body of a card.
func TestBodyCoversEveryKindOfCard(t *testing.T) {
	oneof := (&hubloov1.Card{}).ProtoReflect().Descriptor().Oneofs().ByName("body")
	fields := reflect.TypeFor[card.Body]()
	require.Equal(t, oneof.Fields().Len(), fields.NumField())
	for i := range fields.NumField() {
		field := fields.Field(i)
		t.Run(field.Name, func(t *testing.T) {
			assert.Equal(t, field.Name+"Card", field.Type.Elem().Name())
			var body card.Body
			message := reflect.New(field.Type.Elem())
			reflect.ValueOf(&body).Elem().Field(i).Set(message)

			c, err := card.Draft{Body: body}.Card()

			require.NoError(t, err)
			set := c.ProtoReflect().WhichOneof(oneof)
			require.NotNil(t, set)
			assert.Same(t, message.Interface(), c.ProtoReflect().Get(set).Message().Interface())
		})
	}
}

func TestDraftRefusesABodyOfNoneOrSeveralKinds(t *testing.T) {
	for name, body := range map[string]card.Body{
		"none":    {},
		"several": {Timeline: &hubloov1.TimelineCard{}, Approval: &hubloov1.ApprovalCard{}},
	} {
		_, err := card.Draft{Title: "Deploys", Body: body}.Card()

		require.Error(t, err, name)
	}
}

func TestDraftRefusesACardHeavierThanTheCap(t *testing.T) {
	// The bytes of a field add a tag and a length to the card: the fallback is cut to fit the cap.
	draft := func(fallback int) card.Draft {
		return card.Draft{
			Title: "Changes", Fallback: strings.Repeat("secret ", fallback/7) + strings.Repeat("x", fallback%7),
			Body: card.Body{Timeline: &hubloov1.TimelineCard{}},
		}
	}
	fits := card.MaxCardBytes - 64
	c, err := draft(fits).Card()
	require.NoError(t, err)
	fits += card.MaxCardBytes - proto.Size(c)

	c, err = draft(fits).Card()
	require.NoError(t, err)
	assert.Equal(t, card.MaxCardBytes, proto.Size(c), "a card of the cap fits")
	_, err = draft(fits + 1).Card()

	require.ErrorIs(t, err, agenttools.ErrInvalidInput, "the agent reads why, to show less")
	assert.NotContains(t, err.Error(), "secret", "the error quotes nothing of the card")
	assert.Contains(t, err.Error(), strconv.Itoa(card.MaxCardBytes+1))
}

func TestToolsRefuseACardHeavierThanTheCapBeforeShowingIt(t *testing.T) {
	cards := &fakeCards{ended: ended(hubloov1.CardState_CARD_STATE_ANSWERED, approval())}
	name := strings.Repeat("n", card.MaxCardBytes)

	for _, tool := range []agenttools.Tool{card.AsTool[input](toy{}, cards), card.AsTool[input](question{}, cards)} {
		_, err := call(t, tool, `{"name":"`+name+`"}`)

		require.ErrorIs(t, err, agenttools.ErrInvalidInput, tool.Name())
	}
	assert.Empty(t, cards.shown)
	assert.Empty(t, cards.asked)
}
