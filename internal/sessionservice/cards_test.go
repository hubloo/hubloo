package sessionservice_test

import (
	"context"
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// invocation is a call of the tool named tool by the agent of a session.
func (e *env) invocation(sessionID, tool string) agenttools.Invocation {
	return agenttools.Invocation{UserID: e.owner, SessionID: sessionID, Tool: tool, Input: json.RawMessage(`{}`)}
}

// timelineDraft is a card of show_timeline with one event, named title.
func timelineDraft(key, title string) card.Draft {
	return card.Draft{
		Key: key, Title: title, Fallback: "09:00 " + title, Symbol: "clock",
		Body: card.Body{Timeline: &hubloov1.TimelineCard{Events: []*hubloov1.TimelineEvent{{Title: title}}}},
	}
}

// approvalDraft is a card with the body of an approval, the asking card of these tests.
func approvalDraft() card.Draft {
	return card.Draft{
		Title: "Deploy", Fallback: "Approve: Deploy", Symbol: "shield",
		Body: card.Body{Approval: &hubloov1.ApprovalCard{Action: "Deploy"}},
	}
}

// approved is the answer that approves an approval card.
func approved() *hubloov1.CardAnswer {
	return &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Approval{Approval: &hubloov1.ApprovalAnswer{}}}
}

// cardItem returns the item of a card of a session, as the conversation lists it.
func (e *env) cardItem(t *testing.T, sessionID, cardID string) *hubloov1.Item {
	t.Helper()
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: sessionID})
	require.NoError(t, err)
	for _, it := range items.GetItems() {
		if it.GetCard().GetCardId() == cardID {
			return it
		}
	}
	t.Fatalf("no item holds the card %s", cardID)
	return nil
}

// waitItem waits until the conversation of a session holds an item that matches.
func (e *env) waitItem(t *testing.T, sessionID string, match func(*hubloov1.Item) bool) {
	t.Helper()
	require.Eventually(t, func() bool {
		items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: sessionID})
		return err == nil && slices.ContainsFunc(items.GetItems(), match)
	}, waitFor, time.Millisecond)
}

// saidHello tells whether an item is the first message of the session, as the agent took it.
func saidHello(it *hubloov1.Item) bool { return it.GetUserMessage().GetText() == "hello" }

// cardRecord returns the index of a card of a session.
func (e *env) cardRecord(t *testing.T, sessionID, cardID string) card.Record {
	t.Helper()
	var rec card.Record
	require.NoError(t, e.store.Read(t.Context(), func(ctx context.Context, tx store.Tx) error {
		var err error
		rec, err = tx.Cards().Get(ctx, e.owner, sessionID, cardID)
		return err
	}))
	return rec
}

// asked is how a call of Ask ended.
type asked struct {
	card *hubloov1.Card
	err  error
}

// ask asks the user with an approval card in the background, and returns the id of the card once
// it waits and its session says so, and where the end of the call comes.
func (e *env) ask(ctx context.Context, t *testing.T, sessionID string) (string, <-chan asked) {
	t.Helper()
	return e.askWith(ctx, t, sessionID, approvalDraft(), nil)
}

// askWith asks the user with the card of d in the background, its answers checked by check, and
// returns the id of the card once it waits and its session says so, and where the end of the call
// comes. No other card of the session may wait.
func (e *env) askWith(
	ctx context.Context, t *testing.T, sessionID string, d card.Draft, check func(*hubloov1.CardAnswer) error,
) (string, <-chan asked) {
	t.Helper()
	ended := make(chan asked, 1)
	go func() {
		c, err := e.cards.Ask(ctx, e.invocation(sessionID, "request_approval"), d, check)
		ended <- asked{card: c, err: err}
	}()
	var cardID string
	require.Eventually(t, func() bool {
		waiting := e.waits.Waiting(sessionID)
		if len(waiting) == 0 {
			return false
		}
		cardID = waiting[0]
		return true
	}, waitFor, time.Millisecond)
	e.session(t, sessionID, inState(waiting))
	return cardID, ended
}

// end waits for the end of a call of Ask.
func end(t *testing.T, ended <-chan asked) asked {
	t.Helper()
	select {
	case a := <-ended:
		return a
	case <-time.After(waitFor):
		t.Fatal("the question did not end")
		return asked{}
	}
}

func TestShowStoresACardItem(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)

	shown, err := e.cards.Show(t.Context(), e.invocation(s.GetId(), "show_timeline"), timelineDraft("", "Build"))

	require.NoError(t, err)
	assert.True(t, id.HasPrefix(shown.GetCardId(), "crd"))
	assert.Equal(t, hubloov1.CardState_CARD_STATE_SHOWN, shown.GetState())
	assert.Equal(t, "show_timeline", shown.GetToolName())
	assert.Equal(t, int32(card.ComponentVersion), shown.GetComponentVersion())
	assert.Equal(t, "Build", shown.GetTitle())
	assert.Equal(t, "Build", shown.GetTimeline().GetEvents()[0].GetTitle())
	it := e.cardItem(t, s.GetId(), shown.GetCardId())
	assert.True(t, proto.Equal(shown, it.GetCard()), "the item holds the card")
	published := e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetCard() != nil })
	assert.True(t, proto.Equal(shown, published.GetEvent().GetItem().GetCard()))
	assert.Equal(t, it.GetId(), published.GetEvent().GetItem().GetId())
	rec := e.cardRecord(t, s.GetId(), shown.GetCardId())
	assert.Equal(t, card.Record{
		SessionID: s.GetId(), CardID: shown.GetCardId(), ItemID: it.GetId(), State: hubloov1.CardState_CARD_STATE_SHOWN,
	}, rec)
	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.True(t, got.GetUnread(), "the user has a card to see")

	again, err := e.cards.Show(t.Context(), e.invocation(s.GetId(), "show_timeline"), timelineDraft("", "Build"))
	require.NoError(t, err)
	assert.NotEqual(t, shown.GetCardId(), again.GetCardId(), "a card without a key is a new card")
}

func TestShowRefusesADraftWithoutOneBody(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	d := timelineDraft("", "Build")
	d.Body.Approval = &hubloov1.ApprovalCard{}

	_, err := e.cards.Show(t.Context(), e.invocation(s.GetId(), "show_timeline"), d)

	require.Error(t, err)
}

func TestShowAndAskRefuseACardHeavierThanTheCap(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	shown := timelineDraft("", "Build")
	shown.Fallback = strings.Repeat("x", card.MaxCardBytes)
	asked := approvalDraft()
	asked.Fallback = shown.Fallback

	_, err := e.cards.Show(t.Context(), e.invocation(s.GetId(), "show_timeline"), shown)
	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	_, err = e.cards.Ask(t.Context(), e.invocation(s.GetId(), "request_approval"), asked, nil)
	require.ErrorIs(t, err, agenttools.ErrInvalidInput)

	assert.Empty(t, e.waits.Waiting(s.GetId()), "no card waits")
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	for _, it := range items.GetItems() {
		assert.Nil(t, it.GetCard(), "no card is kept")
	}
}

func TestShowWithTheSameKeyReplacesTheCardInPlace(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	inv := e.invocation(s.GetId(), "show_timeline")
	first, err := e.cards.Show(t.Context(), inv, timelineDraft("deploy", "Building"))
	require.NoError(t, err)
	before := e.cardItem(t, s.GetId(), first.GetCardId())
	other, err := e.cards.Show(t.Context(), inv, timelineDraft("", "Tests"))
	require.NoError(t, err)

	second, err := e.cards.Show(t.Context(), inv, timelineDraft("deploy", "Deployed"))

	require.NoError(t, err)
	assert.Equal(t, first.GetCardId(), second.GetCardId(), "the key names the card")
	assert.Equal(t, "deploy", second.GetKey())
	after := e.cardItem(t, s.GetId(), first.GetCardId())
	assert.Equal(t, before.GetId(), after.GetId())
	assert.Equal(t, before.GetPosition(), after.GetPosition(), "an update never moves the card")
	assert.Less(t, after.GetPosition(), e.cardItem(t, s.GetId(), other.GetCardId()).GetPosition())
	assert.Equal(t, "Deployed", after.GetCard().GetTitle())
	assert.Equal(t, after.GetId(), e.cardRecord(t, s.GetId(), first.GetCardId()).ItemID)
}

func TestShowWithTheKeyOfAWithdrawnCardShowsItAgainAtTheEnd(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	inv := e.invocation(s.GetId(), "show_timeline")
	first, err := e.cards.Show(t.Context(), inv, timelineDraft("deploy", "Building"))
	require.NoError(t, err)
	before := e.cardItem(t, s.GetId(), first.GetCardId())
	require.NoError(t, e.store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
		return tx.Items().Upsert(ctx, e.owner, &hubloov1.Item{Id: before.GetId(), SessionId: s.GetId()})
	}))
	run.emit(executor.ItemUpserted{Item: helloItem()})
	e.waitItem(t, s.GetId(), saidHello)

	again, err := e.cards.Show(t.Context(), inv, timelineDraft("deploy", "Deployed"))

	require.NoError(t, err)
	assert.Equal(t, first.GetCardId(), again.GetCardId())
	after := e.cardItem(t, s.GetId(), first.GetCardId())
	assert.NotEqual(t, before.GetId(), after.GetId(), "the card withdrawn shows again after what came since")
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, after.GetId(), items.GetItems()[len(items.GetItems())-1].GetId())
}

func TestAskWaitsThenStoresTheAnswer(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))

	cardID, ended := e.ask(t.Context(), t, s.GetId())

	waitingItem := e.cardItem(t, s.GetId(), cardID)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_WAITING, waitingItem.GetCard().GetState())
	assert.Equal(t, "request_approval", waitingItem.GetCard().GetToolName())
	assert.Equal(t, hubloov1.CardState_CARD_STATE_WAITING, e.cardRecord(t, s.GetId(), cardID).State)
	select {
	case <-ended:
		t.Fatal("the question ended before the user answered")
	default:
	}
	require.NoError(t, e.waits.Resolve(s.GetId(), cardID, card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: approved()}))
	got := end(t, ended)
	require.NoError(t, got.err)
	assert.Equal(t, cardID, got.card.GetCardId())
	assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, got.card.GetState())
	assert.True(t, proto.Equal(approved(), got.card.GetAnswer()))
	assert.NotNil(t, got.card.GetAnswerTime())
	stored := e.cardItem(t, s.GetId(), cardID)
	assert.Equal(t, waitingItem.GetId(), stored.GetId())
	assert.True(t, proto.Equal(got.card, stored.GetCard()))
	assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, e.cardRecord(t, s.GetId(), cardID).State)
	assert.Empty(t, e.waits.Waiting(s.GetId()))
	e.session(t, s.GetId(), inState(working))
}

func TestAskStoresTheReasonOfADecline(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	cardID, ended := e.ask(t.Context(), t, s.GetId())

	require.NoError(t, e.waits.Resolve(s.GetId(), cardID, card.Outcome{
		State: hubloov1.CardState_CARD_STATE_DECLINED, Comment: "not on a Friday",
	}))

	got := end(t, ended)
	require.NoError(t, got.err)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_DECLINED, got.card.GetState())
	assert.Equal(t, "not on a Friday", got.card.GetAnswer().GetComment())
	assert.Nil(t, got.card.GetAnswer().GetAnswer())
	assert.NotNil(t, got.card.GetAnswerTime())
	assert.Equal(t, hubloov1.CardState_CARD_STATE_DECLINED, e.cardRecord(t, s.GetId(), cardID).State)
	e.session(t, s.GetId(), inState(working))
}

func TestAskEndsCancelledWhenItsContextEnds(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	ctx, cancel := context.WithCancel(t.Context())
	cardID, ended := e.ask(ctx, t, s.GetId())

	cancel()

	got := end(t, ended)
	require.NoError(t, got.err)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_CANCELLED, got.card.GetState())
	assert.Nil(t, got.card.GetAnswer())
	assert.Nil(t, got.card.GetAnswerTime())
	assert.Equal(t, hubloov1.CardState_CARD_STATE_CANCELLED, e.cardItem(t, s.GetId(), cardID).GetCard().GetState())
	assert.Equal(t, hubloov1.CardState_CARD_STATE_CANCELLED, e.cardRecord(t, s.GetId(), cardID).State)
	assert.Empty(t, e.waits.Waiting(s.GetId()))
	require.ErrorIs(t, e.waits.Resolve(s.GetId(), cardID, card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED}),
		card.ErrCardNotWaiting)
	got2, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, waiting, got2.GetState(), "the run that stops the agent says what its session does")
}

func TestAskEndsInTheStateOfItsOutcome(t *testing.T) {
	for _, tc := range []struct {
		name    string
		outcome card.Outcome
		state   hubloov1.CardState
		answer  *hubloov1.CardAnswer
	}{
		{
			name:    "answered with a comment",
			outcome: card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Comment: "go ahead"},
			state:   hubloov1.CardState_CARD_STATE_ANSWERED, answer: &hubloov1.CardAnswer{Comment: "go ahead"},
		},
		{
			name:    "lost",
			outcome: card.Outcome{State: hubloov1.CardState_CARD_STATE_LOST},
			state:   hubloov1.CardState_CARD_STATE_LOST,
		},
		{
			name:    "an outcome no card ends in",
			outcome: card.Outcome{State: hubloov1.CardState_CARD_STATE_SHOWN},
			state:   hubloov1.CardState_CARD_STATE_CANCELLED,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			e := newEnv(t)
			s, _ := e.create(t)
			cardID, ended := e.ask(t.Context(), t, s.GetId())

			require.NoError(t, e.waits.Resolve(s.GetId(), cardID, tc.outcome))

			got := end(t, ended)
			require.NoError(t, got.err)
			assert.Equal(t, tc.state, got.card.GetState())
			assert.True(t, proto.Equal(tc.answer, got.card.GetAnswer()), "answer %v", got.card.GetAnswer())
			assert.Equal(t, tc.state, e.cardRecord(t, s.GetId(), cardID).State)
		})
	}
}

func TestAskKeepsACardARewindWithdrewWithdrawn(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	cardID, ended := e.ask(t.Context(), t, s.GetId())
	itemID := e.cardItem(t, s.GetId(), cardID).GetId()
	require.NoError(t, e.store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
		return tx.Items().Upsert(ctx, e.owner, &hubloov1.Item{Id: itemID, SessionId: s.GetId()})
	}))

	require.NoError(t, e.waits.Resolve(s.GetId(), cardID, card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: approved()}))

	got := end(t, ended)
	require.NoError(t, got.err)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, got.card.GetState())
	var withdrawn *hubloov1.Item
	require.NoError(t, e.store.Read(t.Context(), func(ctx context.Context, tx store.Tx) error {
		var err error
		withdrawn, err = tx.Items().Get(ctx, e.owner, itemID)
		return err
	}))
	assert.Nil(t, withdrawn.GetContent(), "the card withdrawn stays withdrawn")
	rec := e.cardRecord(t, s.GetId(), cardID)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, rec.State, "its index still says how it ended")
	assert.Equal(t, itemID, rec.ItemID)
}

func TestAskTakesNoKey(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	d := approvalDraft()
	d.Key = "deploy"

	_, err := e.cards.Ask(t.Context(), e.invocation(s.GetId(), "request_approval"), d, nil)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Empty(t, e.waits.Waiting(s.GetId()))
}

func TestAskInASessionOfAnotherUserFailsWithoutWaiting(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	inv := e.invocation(s.GetId(), "request_approval")
	inv.UserID = "usr_other"

	_, err := e.cards.Ask(t.Context(), inv, approvalDraft(), nil)

	require.Error(t, err)
	assert.Empty(t, e.waits.Waiting(s.GetId()))
}

func TestASessionWithAWaitingCardStaysWaiting(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	cardID, ended := e.ask(t.Context(), t, s.GetId())

	run.emit(executor.StateChanged{State: working}, executor.ItemUpserted{Item: helloItem()})

	e.waitItem(t, s.GetId(), saidHello)
	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, waiting, got.GetState(), "the card still waits for the user")
	require.NoError(t, e.waits.Resolve(s.GetId(), cardID, card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: approved()}))
	require.NoError(t, end(t, ended).err)
	e.session(t, s.GetId(), inState(working))
}

func TestASessionStaysWaitingWhileAnotherCardWaits(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	first, firstEnded := e.ask(t.Context(), t, s.GetId())
	ended := make(chan asked, 1)
	go func() {
		c, err := e.cards.Ask(t.Context(), e.invocation(s.GetId(), "request_approval"), approvalDraft(), nil)
		ended <- asked{card: c, err: err}
	}()
	require.Eventually(t, func() bool { return len(e.waits.Waiting(s.GetId())) == 2 }, waitFor, time.Millisecond)

	require.NoError(t, e.waits.Resolve(s.GetId(), first, card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: approved()}))

	require.NoError(t, end(t, firstEnded).err)
	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, waiting, got.GetState(), "the other card still waits")
	second := e.waits.Waiting(s.GetId())
	require.Len(t, second, 1)
	require.NoError(t, e.waits.Resolve(s.GetId(), second[0], card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: approved()}))
	require.NoError(t, end(t, ended).err)
	e.session(t, s.GetId(), inState(working))
}

func TestANewEffortWaitsWhileACardIsWaiting(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.ItemUpserted{Item: helloItem()},
		executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	cardID, ended := e.ask(t.Context(), t, s.GetId())
	effort := "max"

	resp, err := e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: s.GetId(), Effort: &effort})

	require.NoError(t, err)
	assert.True(t, resp.GetEffortPending(), "the agent waiting for the card takes it at its next start")
	assert.Equal(t, 1, e.exec.count(), "the update starts no agent while the card waits")
	// What the agent reports meanwhile schedules no restart either: TestAPendingEffortWaitsForTheCards
	// holds the decision of the run to it, which runs away from the run.
	run.emit(executor.StateChanged{State: working}, executor.ItemUpserted{Item: &hubloov1.Item{
		Id: "exec_text", Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "still asking"}},
	}})
	e.waitItem(t, s.GetId(), func(it *hubloov1.Item) bool { return it.GetAgentText().GetText() == "still asking" })
	require.NoError(t, e.waits.Resolve(s.GetId(), cardID, card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: approved()}))
	require.NoError(t, end(t, ended).err)
	run.emit(executor.StateChanged{State: waiting})
	e.exec.next(t)
	assert.Equal(t, "max", e.exec.spec(1).Settings.GetEffort())
}

// approvals is the check of the asking card of these tests, which takes only an approval.
func approvals(a *hubloov1.CardAnswer) error {
	if a.GetApproval() == nil {
		return errors.New("the answer approves nothing")
	}
	return nil
}

// picked is an answer that picks an option of a choice card.
func picked() *hubloov1.CardAnswer {
	return &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Choice{Choice: &hubloov1.ChoiceAnswer{}}}
}

// answerCard is the request that answers a card of a session with a.
func answerCard(sessionID, cardID string, a *hubloov1.CardAnswer) *hubloov1.AnswerCardRequest {
	return &hubloov1.AnswerCardRequest{SessionId: sessionID, CardId: cardID, Answer: a}
}

func TestAnswerCardReleasesTheTool(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	cardID, ended := e.ask(t.Context(), t, s.GetId())
	req := answerCard(s.GetId(), cardID, approved())
	req.CommandId = "cmd_answer"

	require.NoError(t, e.service.AnswerCard(t.Context(), e.owner, req))

	got := end(t, ended)
	require.NoError(t, got.err)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, got.card.GetState())
	assert.True(t, proto.Equal(approved(), got.card.GetAnswer()))
	assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, e.cardItem(t, s.GetId(), cardID).GetCard().GetState())
	assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, e.cardRecord(t, s.GetId(), cardID).State)
	e.session(t, s.GetId(), inState(working))
	require.NoError(t, e.service.AnswerCard(t.Context(), e.owner, req), "a repeat changes nothing")
}

func TestAnswerCardOnACardThatStoppedWaitingIsRefused(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	ctx, cancel := context.WithCancel(t.Context())
	cardID, ended := e.ask(ctx, t, s.GetId())
	cancel()
	require.NoError(t, end(t, ended).err)
	before := e.cardItem(t, s.GetId(), cardID)
	req := answerCard(s.GetId(), cardID, approved())
	req.CommandId = "cmd_late"

	err := e.service.AnswerCard(t.Context(), e.owner, req)

	require.ErrorIs(t, err, card.ErrCardNotWaiting)
	assert.True(t, proto.Equal(before, e.cardItem(t, s.GetId(), cardID)), "the card stays as it ended")
	assert.Equal(t, hubloov1.CardState_CARD_STATE_CANCELLED, e.cardRecord(t, s.GetId(), cardID).State)
	require.ErrorIs(t, e.service.AnswerCard(t.Context(), e.owner, req), card.ErrCardNotWaiting, "nothing was recorded")
	decline := &hubloov1.AnswerCardRequest{SessionId: s.GetId(), CardId: cardID, Decline: true}
	require.ErrorIs(t, e.service.AnswerCard(t.Context(), e.owner, decline), card.ErrCardNotWaiting)
	require.ErrorIs(t, e.service.AnswerCard(t.Context(), e.owner, answerCard(s.GetId(), "crd_never", approved())),
		card.ErrCardNotWaiting)
	require.ErrorIs(t, e.service.AnswerCard(t.Context(), "usr_other", answerCard(s.GetId(), cardID, approved())),
		session.ErrNotFound)
}

func TestAnswerCardWithAnAnswerTheKindRefusesKeepsItWaiting(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	cardID, ended := e.askWith(t.Context(), t, s.GetId(), approvalDraft(), approvals)
	req := answerCard(s.GetId(), cardID, picked())
	req.CommandId = "cmd_answer"

	err := e.service.AnswerCard(t.Context(), e.owner, req)

	require.ErrorIs(t, err, card.ErrInvalidAnswer)
	require.ErrorIs(t, e.service.AnswerCard(t.Context(), e.owner, answerCard(s.GetId(), cardID, nil)), card.ErrInvalidAnswer,
		"an answer is required unless the card is declined")
	assert.Equal(t, []string{cardID}, e.waits.Waiting(s.GetId()))
	assert.Equal(t, hubloov1.CardState_CARD_STATE_WAITING, e.cardItem(t, s.GetId(), cardID).GetCard().GetState())
	assert.Equal(t, hubloov1.CardState_CARD_STATE_WAITING, e.cardRecord(t, s.GetId(), cardID).State)
	req.Answer = approved()
	require.NoError(t, e.service.AnswerCard(t.Context(), e.owner, req), "the command refused applies once its answer fits")
	got := end(t, ended)
	require.NoError(t, got.err)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, got.card.GetState())
	assert.True(t, proto.Equal(approved(), got.card.GetAnswer()), "the card ends on the answer it took, none it refused: %v",
		got.card.GetAnswer())
}

func TestAnswerCardRefusesATypedAnswer(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	acceptAll := func(*hubloov1.CardAnswer) error { return nil }
	cardID, ended := e.askWith(t.Context(), t, s.GetId(), approvalDraft(), acceptAll)
	typed := &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Text{Text: "yes"}}

	err := e.service.AnswerCard(t.Context(), e.owner, answerCard(s.GetId(), cardID, typed))

	require.ErrorIs(t, err, card.ErrInvalidAnswer, "only a message of the composer answers in words")
	assert.Equal(t, []string{cardID}, e.waits.Waiting(s.GetId()), "the card still waits")
	require.NoError(t, e.service.AnswerCard(t.Context(), e.owner, answerCard(s.GetId(), cardID, approved())))
	got := end(t, ended)
	require.NoError(t, got.err)
	assert.True(t, proto.Equal(approved(), got.card.GetAnswer()), "answer %v", got.card.GetAnswer())
}

func TestADeclineEndsDeclinedWithItsReason(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	refuseAll := func(*hubloov1.CardAnswer) error { return errors.New("no answer fits") }
	cardID, ended := e.askWith(t.Context(), t, s.GetId(), approvalDraft(), refuseAll)

	require.NoError(t, e.service.AnswerCard(t.Context(), e.owner, &hubloov1.AnswerCardRequest{
		SessionId: s.GetId(), CardId: cardID, Decline: true, Answer: &hubloov1.CardAnswer{Comment: "not on a Friday"},
	}))

	got := end(t, ended)
	require.NoError(t, got.err)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_DECLINED, got.card.GetState())
	assert.Equal(t, "not on a Friday", got.card.GetAnswer().GetComment())
	assert.Nil(t, got.card.GetAnswer().GetAnswer())
	assert.Equal(t, hubloov1.CardState_CARD_STATE_DECLINED, e.cardRecord(t, s.GetId(), cardID).State)
	e.session(t, s.GetId(), inState(working))
}

// migrationDraft is a card of show_timeline that follows a migration, with a button that pauses it.
func migrationDraft() card.Draft {
	d := timelineDraft("", "PostgreSQL migration")
	d.Actions = []*hubloov1.CardAction{{ActionId: "act_pause", Label: "Pause"}}
	return d
}

// paused is the sentence the agent is given when the user pauses the migration of migrationDraft.
const paused = "The user clicked “Pause” on the card “PostgreSQL migration”."

// clickedItems returns the messages of the user of a session that pause the migration of
// migrationDraft.
func clickedItems(t *testing.T, e *env, sessionID string) []*hubloov1.UserMessage {
	t.Helper()
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: sessionID})
	require.NoError(t, err)
	var clicked []*hubloov1.UserMessage
	for _, it := range items.GetItems() {
		if m := it.GetUserMessage(); m.GetText() == paused {
			clicked = append(clicked, m)
		}
	}
	return clicked
}

func TestActOnCardSendsTheAgentAMessageMarkedWithTheAction(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	shown, err := e.cards.Show(t.Context(), e.invocation(s.GetId(), "show_timeline"), migrationDraft())
	require.NoError(t, err)
	req := &hubloov1.ActOnCardRequest{SessionId: s.GetId(), CardId: shown.GetCardId(), ActionId: "act_pause", CommandId: "cmd_pause"}

	require.NoError(t, e.service.ActOnCard(t.Context(), e.owner, req))
	require.NoError(t, e.service.ActOnCard(t.Context(), e.owner, req), "a repeat changes nothing")

	assert.Equal(t, []sent{{id: "msg_1", text: "hello"}, {id: "cmd_pause", text: paused}}, run.messages())
	queued := userItem("exec_click", "cmd_pause", paused)
	queued.GetUserMessage().Queued = true
	run.emit(executor.ItemUpserted{Item: queued})
	e.waitItem(t, s.GetId(), func(it *hubloov1.Item) bool { return it.GetUserMessage().GetQueued() })
	run.emit(executor.ItemUpserted{Item: userItem("exec_click", "cmd_pause", paused)})
	e.waitItem(t, s.GetId(), func(it *hubloov1.Item) bool {
		return it.GetUserMessage().GetText() == paused && !it.GetUserMessage().GetQueued()
	})
	clicked := clickedItems(t, e, s.GetId())
	require.Len(t, clicked, 1)
	assert.True(t, proto.Equal(&hubloov1.CardActionRef{CardId: shown.GetCardId(), ActionId: "act_pause"}, clicked[0].GetCardAction()),
		"the message names the button: %v", clicked[0].GetCardAction())
	assert.True(t, proto.Equal(shown, e.cardItem(t, s.GetId(), shown.GetCardId()).GetCard()), "the card itself is unchanged")
	unknown := &hubloov1.ActOnCardRequest{SessionId: s.GetId(), CardId: shown.GetCardId(), ActionId: "act_none"}
	require.ErrorIs(t, e.service.ActOnCard(t.Context(), e.owner, unknown), card.ErrCardNotFound)
	unknown = &hubloov1.ActOnCardRequest{SessionId: s.GetId(), CardId: "crd_none", ActionId: "act_pause"}
	require.ErrorIs(t, e.service.ActOnCard(t.Context(), e.owner, unknown), card.ErrCardNotFound)
	assert.Len(t, run.messages(), 2, "a button the session does not hold sends nothing")
	require.NoError(t, e.service.ActOnCard(t.Context(), e.owner, &hubloov1.ActOnCardRequest{
		SessionId: s.GetId(), CardId: shown.GetCardId(), ActionId: "act_pause",
	}))
	messages := run.messages()
	require.Len(t, messages, 3)
	assert.True(t, id.HasPrefix(messages[2].id, "msg"), "a click without a command is a message of its own: %s", messages[2].id)
	assert.Equal(t, paused, messages[2].text)
}

func TestACardActionGivenAgainAfterARestartKeepsItsCard(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, run := before.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: working})
	before.session(t, s.GetId(), inState(working))
	shown, err := before.cards.Show(t.Context(), before.invocation(s.GetId(), "show_timeline"), migrationDraft())
	require.NoError(t, err)
	require.NoError(t, before.service.ActOnCard(t.Context(), before.owner, &hubloov1.ActOnCardRequest{
		SessionId: s.GetId(), CardId: shown.GetCardId(), ActionId: "act_pause", CommandId: "cmd_pause",
	}))
	queued := userItem("exec_click", "cmd_pause", paused)
	queued.GetUserMessage().Queued = true
	run.emit(executor.ItemUpserted{Item: queued})
	before.waitItem(t, s.GetId(), func(it *hubloov1.Item) bool { return it.GetUserMessage().GetCardAction() != nil })
	stopBefore(t, before)
	after := newEnvWith(t, db, fakeMachine{})

	require.NoError(t, after.service.Resume(t.Context()))

	again := after.exec.next(t)
	require.Eventually(t, func() bool {
		return slices.ContainsFunc(again.messages(), func(m sent) bool {
			return m.id == "cmd_pause" && m.text == paused && m.again
		})
	}, waitFor, time.Millisecond)
	again.emit(executor.ItemUpserted{Item: userItem("exec_again", "cmd_pause", paused)})
	after.waitItem(t, s.GetId(), func(it *hubloov1.Item) bool {
		return it.GetUserMessage().GetText() == paused && !it.GetUserMessage().GetQueued()
	})
	clicked := clickedItems(t, after, s.GetId())
	require.Len(t, clicked, 1)
	assert.Equal(t, shown.GetCardId(), clicked[0].GetCardAction().GetCardId(), "the message given again still names its button")
	assert.Equal(t, "act_pause", clicked[0].GetCardAction().GetActionId())
}

func TestAClickTheAgentLetGoTwiceKeepsItsCard(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	shown, err := e.cards.Show(t.Context(), e.invocation(s.GetId(), "show_timeline"), migrationDraft())
	require.NoError(t, err)
	require.NoError(t, e.service.ActOnCard(t.Context(), e.owner, &hubloov1.ActOnCardRequest{
		SessionId: s.GetId(), CardId: shown.GetCardId(), ActionId: "act_pause", CommandId: "cmd_pause",
	}))
	run.emit(executor.ItemUpserted{Item: queuedItem("q1", "cmd_pause", paused)})
	e.waitItem(t, s.GetId(), func(it *hubloov1.Item) bool { return it.GetUserMessage().GetQueued() })
	untaken := executor.Untaken{ClientMessageID: "cmd_pause", ItemID: "q1", Text: paused}

	run.emit(untaken)
	require.Eventually(t, func() bool { return len(run.messages()) == 3 }, waitFor, time.Millisecond)
	untaken.ItemID = "q2"
	run.emit(executor.ItemUpserted{Item: queuedItem("q2", "cmd_pause", paused)}, untaken)

	e.waitItem(t, s.GetId(), func(it *hubloov1.Item) bool {
		return it.GetUserMessage().GetText() == paused && !it.GetUserMessage().GetQueued()
	})
	clicked := clickedItems(t, e, s.GetId())
	require.Len(t, clicked, 1, "the click stays as a message the agent never got")
	assert.True(t, proto.Equal(&hubloov1.CardActionRef{CardId: shown.GetCardId(), ActionId: "act_pause"}, clicked[0].GetCardAction()),
		"the message still names its button: %v", clicked[0].GetCardAction())
}

func TestAClickWhileACardWaitsIsQueuedAndAnswersNothing(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	shown, err := e.cards.Show(t.Context(), e.invocation(s.GetId(), "show_timeline"), migrationDraft())
	require.NoError(t, err)
	cardID, ended := e.ask(t.Context(), t, s.GetId())

	require.NoError(t, e.service.ActOnCard(t.Context(), e.owner, &hubloov1.ActOnCardRequest{
		SessionId: s.GetId(), CardId: shown.GetCardId(), ActionId: "act_pause", CommandId: "cmd_pause",
	}))

	assert.Equal(t, []sent{{id: "msg_1", text: "hello"}, {id: "cmd_pause", text: paused}}, run.messages(),
		"the click goes to the agent, which queues it behind its card")
	assert.Equal(t, []string{cardID}, e.waits.Waiting(s.GetId()), "the card still waits")
	assert.Equal(t, hubloov1.CardState_CARD_STATE_WAITING, e.cardRecord(t, s.GetId(), cardID).State)
	e.session(t, s.GetId(), inState(waiting))
	run.emit(executor.ItemUpserted{Item: queuedItem("q1", "cmd_pause", paused)})
	e.waitItem(t, s.GetId(), func(it *hubloov1.Item) bool {
		return it.GetUserMessage().GetQueued() && it.GetUserMessage().GetCardAction().GetActionId() == "act_pause"
	})
	require.NoError(t, e.service.AnswerCard(t.Context(), e.owner, answerCard(s.GetId(), cardID, approved())))
	got := end(t, ended)
	require.NoError(t, got.err)
	assert.True(t, proto.Equal(approved(), got.card.GetAnswer()), "the card takes the answer the user gave it")
}

// askAnother asks the user with a second approval card in the background, while a first waits,
// and returns the id of the card once it waits and where the end of the call comes.
func (e *env) askAnother(t *testing.T, sessionID, first string) (string, <-chan asked) {
	t.Helper()
	ended := make(chan asked, 1)
	go func() {
		c, err := e.cards.Ask(t.Context(), e.invocation(sessionID, "request_approval"), approvalDraft(), approvals)
		ended <- asked{card: c, err: err}
	}()
	var second string
	require.Eventually(t, func() bool {
		for _, cardID := range e.waits.Waiting(sessionID) {
			if cardID != first {
				second = cardID
				return true
			}
		}
		return false
	}, waitFor, time.Millisecond)
	return second, ended
}

func TestAMessageWhileCardsWaitAnswersThoseItNames(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	first, firstEnded := e.ask(t.Context(), t, s.GetId())
	second, secondEnded := e.askAnother(t, s.GetId(), first)
	words := &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_words", Text: "Deploy it on Monday", AnswersCardIds: []string{first, second},
	}

	require.NoError(t, e.service.Send(t.Context(), e.owner, words))
	require.NoError(t, e.service.Send(t.Context(), e.owner, words), "a repeat changes nothing")

	typed := &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Text{Text: "Deploy it on Monday"}}
	for _, ended := range []<-chan asked{firstEnded, secondEnded} {
		got := end(t, ended)
		require.NoError(t, got.err)
		assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, got.card.GetState())
		assert.True(t, proto.Equal(typed, got.card.GetAnswer()), "answer %v", got.card.GetAnswer())
	}
	assert.Equal(t, []sent{{id: "msg_1", text: "hello"}}, run.messages(), "the agent reads the message as the answer of its cards")
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	var kept []*hubloov1.UserMessage
	for _, it := range items.GetItems() {
		if m := it.GetUserMessage(); m.GetClientMessageId() == "msg_words" {
			kept = append(kept, m)
		}
	}
	require.Len(t, kept, 1, "the message is kept once")
	assert.Equal(t, "Deploy it on Monday", kept[0].GetText())
	assert.False(t, kept[0].GetQueued())
	assert.False(t, kept[0].GetUnacknowledged(), "no agent is to be given it again")
	e.session(t, s.GetId(), inState(working))

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_after", Text: "and then?",
	}))
	assert.Equal(t, []sent{{id: "msg_1", text: "hello"}, {id: "msg_after", text: "and then?"}}, run.messages(),
		"a message while no card waits goes to the agent")
}

func TestAMessageAnswersOnlyTheWaitingCardsItNames(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	first, firstEnded := e.ask(t.Context(), t, s.GetId())
	second, secondEnded := e.askAnother(t, s.GetId(), first)

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_words", Text: "Only the first",
		AnswersCardIds: []string{"crd_never", first, first},
	}))

	got := end(t, firstEnded)
	require.NoError(t, got.err)
	typed := &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Text{Text: "Only the first"}}
	assert.True(t, proto.Equal(typed, got.card.GetAnswer()), "answer %v", got.card.GetAnswer())
	assert.Equal(t, []string{second}, e.waits.Waiting(s.GetId()), "a card the message does not name keeps waiting")
	assert.Equal(t, []sent{{id: "msg_1", text: "hello"}}, run.messages(), "the message answers the card it names")
	require.NoError(t, e.service.AnswerCard(t.Context(), e.owner, answerCard(s.GetId(), second, approved())))
	got = end(t, secondEnded)
	require.NoError(t, got.err)
	assert.True(t, proto.Equal(approved(), got.card.GetAnswer()), "the card takes the answer the user gave it")
}

func TestAMessageSentBeforeTheCardAppearedAnswersNothing(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.StateChanged{State: working})
	e.session(t, s.GetId(), inState(working))
	cardID, ended := e.ask(t.Context(), t, s.GetId())

	// The app had not shown the card yet: the message names none.
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_early", Text: "go ahead and deploy too",
	}))

	assert.Equal(t, []sent{{id: "msg_1", text: "hello"}, {id: "msg_early", text: "go ahead and deploy too"}}, run.messages(),
		"the agent is given the message, queued behind its card")
	assert.Equal(t, []string{cardID}, e.waits.Waiting(s.GetId()), "the card still waits")
	assert.Equal(t, hubloov1.CardState_CARD_STATE_WAITING, e.cardRecord(t, s.GetId(), cardID).State)
	e.session(t, s.GetId(), inState(waiting))
	require.NoError(t, e.service.AnswerCard(t.Context(), e.owner, answerCard(s.GetId(), cardID, approved())))
	got := end(t, ended)
	require.NoError(t, got.err)
	assert.True(t, proto.Equal(approved(), got.card.GetAnswer()), "the card takes the answer the user gave it")
}

func TestAMessageNamingCardsThatEndedGoesToTheAgent(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	ctx, cancel := context.WithCancel(t.Context())
	cardID, ended := e.ask(ctx, t, s.GetId())
	cancel()
	require.NoError(t, end(t, ended).err)

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_late", Text: "yes", AnswersCardIds: []string{cardID},
	}))

	assert.Equal(t, []sent{{id: "msg_1", text: "hello"}, {id: "msg_late", text: "yes"}}, run.messages())
	assert.Equal(t, hubloov1.CardState_CARD_STATE_CANCELLED, e.cardRecord(t, s.GetId(), cardID).State)
}

func TestACommentLongerThanAMessageIsRefused(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	cardID, ended := e.ask(t.Context(), t, s.GetId())
	long := &hubloov1.AnswerCardRequest{
		SessionId: s.GetId(), CardId: cardID, Decline: true,
		Answer: &hubloov1.CardAnswer{Comment: strings.Repeat("a", sessionservice.MaxText+1)},
	}

	err := e.service.AnswerCard(t.Context(), e.owner, long)

	require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)
	assert.Equal(t, []string{cardID}, e.waits.Waiting(s.GetId()), "the card still waits")
	long.Answer.Comment = strings.Repeat("a", sessionservice.MaxText)
	require.NoError(t, e.service.AnswerCard(t.Context(), e.owner, long))
	assert.Equal(t, hubloov1.CardState_CARD_STATE_DECLINED, end(t, ended).card.GetState())
}

func TestAMessageWithImagesAnswersNoCard(t *testing.T) {
	for _, tc := range []struct{ name, text string }{
		{name: "with words", text: "Like this"},
		{name: "images alone"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			e := newEnv(t)
			s, run := e.create(t)
			run.emit(executor.StateChanged{State: working})
			e.session(t, s.GetId(), inState(working))
			cardID, ended := e.ask(t.Context(), t, s.GetId())

			require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
				SessionId: s.GetId(), ClientMessageId: "msg_shot", Text: tc.text, AnswersCardIds: []string{cardID},
				Images: []*hubloov1.ImageAttachment{screenshot(t, 4, 4)},
			}))

			messages := run.messages()
			require.Len(t, messages, 2, "the agent is given the message, queued behind its card")
			assert.Equal(t, "msg_shot", messages[1].id)
			assert.Equal(t, tc.text, messages[1].text)
			assert.Len(t, messages[1].images, 1, "the agent is given the images")
			assert.Equal(t, []string{cardID}, e.waits.Waiting(s.GetId()), "the card still waits")
			assert.Equal(t, hubloov1.CardState_CARD_STATE_WAITING, e.cardRecord(t, s.GetId(), cardID).State)
			require.NoError(t, e.service.AnswerCard(t.Context(), e.owner, answerCard(s.GetId(), cardID, approved())))
			got := end(t, ended)
			require.NoError(t, got.err)
			assert.True(t, proto.Equal(approved(), got.card.GetAnswer()), "the card takes the answer the user gave it")
		})
	}
}

func TestTheWaitingCardsAreCancelledBeforeTheTurnStops(t *testing.T) {
	for _, tc := range []struct {
		name string
		stop func(t *testing.T, e *env, sessionID string)
	}{
		{name: "interrupt", stop: func(t *testing.T, e *env, sessionID string) {
			t.Helper()
			require.NoError(t, e.service.Interrupt(t.Context(), e.owner, &hubloov1.InterruptSessionRequest{SessionId: sessionID}))
		}},
		{name: "send now", stop: func(t *testing.T, e *env, sessionID string) {
			t.Helper()
			sent, err := e.service.SendNow(t.Context(), e.owner, &hubloov1.SendMessageNowRequest{
				SessionId: sessionID, ClientMessageId: "msg_q1",
			})
			require.NoError(t, err)
			assert.True(t, sent)
		}},
		{name: "message with images sent now", stop: func(t *testing.T, e *env, sessionID string) {
			t.Helper()
			require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{
				SessionId: sessionID, ClientMessageId: "msg_shot", Now: true,
				Images: []*hubloov1.ImageAttachment{screenshot(t, 4, 4)},
			}))
		}},
		{name: "rewind", stop: func(t *testing.T, e *env, sessionID string) {
			t.Helper()
			_, err := e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{
				SessionId: sessionID, ClientMessageId: "msg_2", Mode: hubloov1.RewindMode_REWIND_MODE_CONVERSATION,
			})
			require.NoError(t, err)
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			e := newEnv(t)
			s, run := e.create(t)
			converse(t, e, run)
			run.emit(executor.ItemUpserted{Item: queuedItem("q1", "msg_q1", "and this")})
			e.frame(t, isItem)
			cardID, ended := e.ask(t.Context(), t, s.GetId())
			stopped, waitingAtStop := false, []string{"not stopped"}
			run.mu.Lock()
			run.onStop = func() { stopped, waitingAtStop = true, e.waits.Waiting(s.GetId()) }
			run.mu.Unlock()

			tc.stop(t, e, s.GetId())

			require.True(t, stopped, "the turn is stopped")
			assert.Empty(t, waitingAtStop, "no card waits any more as the turn stops")
			got := end(t, ended)
			require.NoError(t, got.err)
			assert.Equal(t, hubloov1.CardState_CARD_STATE_CANCELLED, got.card.GetState())
			assert.Equal(t, hubloov1.CardState_CARD_STATE_CANCELLED, e.cardRecord(t, s.GetId(), cardID).State)
		})
	}
}

func TestAnInterruptCancelsTheWaitingCards(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	cardID, ended := e.ask(t.Context(), t, s.GetId())

	require.NoError(t, e.service.Interrupt(t.Context(), e.owner, &hubloov1.InterruptSessionRequest{
		SessionId: s.GetId(), CommandId: "cmd_interrupt",
	}))

	got := end(t, ended)
	require.NoError(t, got.err)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_CANCELLED, got.card.GetState())
	assert.Equal(t, hubloov1.CardState_CARD_STATE_CANCELLED, e.cardRecord(t, s.GetId(), cardID).State)
	run.mu.Lock()
	assert.Equal(t, 1, run.interrupts)
	run.mu.Unlock()
	require.ErrorIs(t, e.service.AnswerCard(t.Context(), e.owner, answerCard(s.GetId(), cardID, approved())),
		card.ErrCardNotWaiting, "an answer after the interrupt finds nothing waiting")
}

func TestARestartMarksWaitingCardsLost(t *testing.T) {
	for _, tc := range []struct {
		name  string
		state hubloov1.SessionState
	}{
		{name: "waiting for the card", state: waiting},
		{name: "at work", state: working},
	} {
		t.Run(tc.name, func(t *testing.T) {
			db := sqlitetest.Open(t)
			before := newEnvWith(t, db, fakeMachine{})
			s, run := before.create(t)
			run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: working})
			before.session(t, s.GetId(), inState(working))
			ctx, cancel := context.WithCancel(t.Context())
			cardID, ended := before.ask(ctx, t, s.GetId())
			defer func() {
				cancel()
				end(t, ended)
			}()
			stopBefore(t, before)
			_, err := db.ExecContext(t.Context(), "UPDATE sessions SET state = ? WHERE id = ?", int32(tc.state), s.GetId())
			require.NoError(t, err)
			after := newEnvWith(t, db, fakeMachine{})

			require.NoError(t, after.service.Resume(t.Context()))

			assert.Equal(t, hubloov1.CardState_CARD_STATE_LOST, after.cardItem(t, s.GetId(), cardID).GetCard().GetState())
			assert.Equal(t, hubloov1.CardState_CARD_STATE_LOST, after.cardRecord(t, s.GetId(), cardID).State)
			require.ErrorIs(t, after.service.AnswerCard(t.Context(), after.owner, answerCard(s.GetId(), cardID, approved())),
				card.ErrCardNotWaiting)
		})
	}
}

func TestAClickQueuedBehindALostCardIsGivenAgain(t *testing.T) {
	for _, tc := range []struct {
		name string
		// stopped tells that the service stopped, which ends the calls of the tools of its agents,
		// rather than crashed, which leaves them as they were.
		stopped bool
	}{
		{name: "after a crash"},
		{name: "after a stop of the service", stopped: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			db := sqlitetest.Open(t)
			before := newEnvWith(t, db, fakeMachine{})
			s, run := before.create(t)
			run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: working})
			before.session(t, s.GetId(), inState(working))
			shown, err := before.cards.Show(t.Context(), before.invocation(s.GetId(), "show_timeline"), migrationDraft())
			require.NoError(t, err)
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			cardID, ended := before.ask(ctx, t, s.GetId())
			require.NoError(t, before.service.ActOnCard(t.Context(), before.owner, &hubloov1.ActOnCardRequest{
				SessionId: s.GetId(), CardId: shown.GetCardId(), ActionId: "act_pause", CommandId: "cmd_pause",
			}))
			run.emit(executor.ItemUpserted{Item: queuedItem("exec_click", "cmd_pause", paused)})
			before.waitItem(t, s.GetId(), func(it *hubloov1.Item) bool { return it.GetUserMessage().GetCardAction() != nil })
			stopBefore(t, before)
			if tc.stopped {
				cancel()
				assert.Equal(t, hubloov1.CardState_CARD_STATE_CANCELLED, end(t, ended).card.GetState(),
					"the tool returns as its call ends")
			} else {
				// The call outlives the crash; it ends with the test.
				defer func() {
					cancel()
					end(t, ended)
				}()
			}
			after := newEnvWith(t, db, fakeMachine{})

			require.NoError(t, after.service.Resume(t.Context()))

			assert.Equal(t, hubloov1.CardState_CARD_STATE_LOST, after.cardItem(t, s.GetId(), cardID).GetCard().GetState())
			assert.Equal(t, hubloov1.CardState_CARD_STATE_LOST, after.cardRecord(t, s.GetId(), cardID).State)
			again := after.exec.next(t)
			require.Eventually(t, func() bool {
				return slices.ContainsFunc(again.messages(), func(m sent) bool {
					return m.id == "cmd_pause" && m.text == paused && m.again
				})
			}, waitFor, time.Millisecond, "the click queued behind the card goes to the agent started again")
		})
	}
}

func TestARestartLeavesAWithdrawnWaitingCardWithdrawn(t *testing.T) {
	db := sqlitetest.Open(t)
	before := newEnvWith(t, db, fakeMachine{})
	s, _ := before.create(t)
	ctx, cancel := context.WithCancel(t.Context())
	cardID, ended := before.ask(ctx, t, s.GetId())
	defer func() {
		cancel()
		end(t, ended)
	}()
	itemID := before.cardRecord(t, s.GetId(), cardID).ItemID
	require.NoError(t, before.store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
		return tx.Items().Upsert(ctx, before.owner, &hubloov1.Item{Id: itemID, SessionId: s.GetId()})
	}))
	stopBefore(t, before)
	after := newEnvWith(t, db, fakeMachine{})

	require.NoError(t, after.service.Resume(t.Context()))

	assert.Equal(t, hubloov1.CardState_CARD_STATE_LOST, after.cardRecord(t, s.GetId(), cardID).State)
	require.NoError(t, after.store.Read(t.Context(), func(ctx context.Context, tx store.Tx) error {
		it, err := tx.Items().Get(ctx, after.owner, itemID)
		assert.Nil(t, it.GetContent(), "the card stays withdrawn")
		return err
	}))
}

func TestAForkCopiesAWaitingCardAsLostWithItsAssets(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	shot := pngOf(t, 2, 2)
	write(t, folder, "shot.png", shot)
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: folder, Text: "hello", ClientMessageId: "msg_1",
	})
	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)
	run := e.exec.next(t)
	run.forkID = "claude-fork"
	run.emit(executor.ItemUpserted{Item: userItem("u1", "msg_1", "hello")})
	e.waitItem(t, s.GetId(), saidHello)
	site, err := e.cards.Site(t.Context(), e.invocation(s.GetId(), "request_approval"))
	require.NoError(t, err)
	asset, err := site.Asset(t.Context(), "shot.png", 0)
	require.NoError(t, err)
	d := approvalDraft()
	d.Assets = []*hubloov1.CardAsset{asset}
	cardID, ended := e.askWith(t.Context(), t, s.GetId(), d, nil)
	run.emit(executor.ItemUpserted{Item: userItem("u2", "msg_2", "more")})
	e.waitItem(t, s.GetId(), func(it *hubloov1.Item) bool { return it.GetUserMessage().GetText() == "more" })

	forked, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2"})
	require.NoError(t, err)

	fork := forked.GetSession().GetId()
	copied := e.cardItem(t, fork, cardID)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_LOST, copied.GetCard().GetState(), "nothing waits for the answer of the copy")
	assert.Equal(t, card.Record{
		SessionID: fork, CardID: cardID, ItemID: copied.GetId(), State: hubloov1.CardState_CARD_STATE_LOST,
	}, e.cardRecord(t, fork, cardID))
	require.Len(t, copied.GetCard().GetAssets(), 1)
	require.NoError(t, e.store.Read(t.Context(), func(ctx context.Context, tx store.Tx) error {
		_, data, err := tx.Cards().Asset(ctx, e.owner, fork, asset.GetAssetId())
		assert.Equal(t, shot, data, "the fork holds the asset of its card")
		return err
	}))
	assert.Empty(t, e.waits.Waiting(fork))
	require.ErrorIs(t, e.service.AnswerCard(t.Context(), e.owner, answerCard(fork, cardID, approved())), card.ErrCardNotWaiting)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_WAITING, e.cardItem(t, s.GetId(), cardID).GetCard().GetState(),
		"the card of the session forked still waits")
	require.NoError(t, e.service.AnswerCard(t.Context(), e.owner, answerCard(s.GetId(), cardID, approved())))
	assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, end(t, ended).card.GetState())
}

func TestAForkCopiesTheCardsBeforeItsPointAsTheyStand(t *testing.T) {
	e := newEnv(t)
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: t.TempDir(), Text: "hello", ClientMessageId: "msg_1",
	})
	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)
	run := e.exec.next(t)
	run.forkID = "claude-fork"
	run.emit(executor.ItemUpserted{Item: userItem("u1", "msg_1", "hello")})
	e.waitItem(t, s.GetId(), saidHello)
	before, err := e.cards.Show(t.Context(), e.invocation(s.GetId(), "show_timeline"), migrationDraft())
	require.NoError(t, err)
	run.emit(executor.ItemUpserted{Item: userItem("u2", "msg_2", "more")})
	e.waitItem(t, s.GetId(), func(it *hubloov1.Item) bool { return it.GetUserMessage().GetText() == "more" })
	after, err := e.cards.Show(t.Context(), e.invocation(s.GetId(), "show_timeline"), timelineDraft("", "Later"))
	require.NoError(t, err)

	forked, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2"})
	require.NoError(t, err)

	fork := forked.GetSession().GetId()
	copied := e.cardItem(t, fork, before.GetCardId())
	assert.True(t, proto.Equal(before, copied.GetCard()), "a card that waits for nothing is copied as it stands: %v", copied.GetCard())
	assert.Equal(t, card.Record{
		SessionID: fork, CardID: before.GetCardId(), ItemID: copied.GetId(), State: hubloov1.CardState_CARD_STATE_SHOWN,
	}, e.cardRecord(t, fork, before.GetCardId()))
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: fork})
	require.NoError(t, err)
	assert.False(t, slices.ContainsFunc(items.GetItems(), func(it *hubloov1.Item) bool {
		return it.GetCard().GetCardId() == after.GetCardId()
	}), "a card after the point of the fork is not copied")
	require.ErrorIs(t, e.store.Read(t.Context(), func(ctx context.Context, tx store.Tx) error {
		_, err := tx.Cards().Get(ctx, e.owner, fork, after.GetCardId())
		return err
	}), card.ErrCardNotFound)
}

func TestDeletingASessionCancelsItsWaitingCards(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	_, ended := e.ask(t.Context(), t, s.GetId())

	require.NoError(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: s.GetId()}))

	got := end(t, ended)
	require.NoError(t, got.err, "the card of a deleted session ends with nothing left to keep")
	assert.Equal(t, hubloov1.CardState_CARD_STATE_CANCELLED, got.card.GetState())
	assert.Empty(t, e.waits.Waiting(s.GetId()))
}
