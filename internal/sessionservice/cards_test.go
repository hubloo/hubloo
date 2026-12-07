package sessionservice_test

import (
	"context"
	"encoding/json"
	"slices"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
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

// approvalDraft is a card of request_approval.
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
	ended := make(chan asked, 1)
	go func() {
		c, err := e.cards.Ask(ctx, e.invocation(sessionID, "request_approval"), approvalDraft(), nil)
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
	run.emit(executor.StateChanged{State: working}, executor.ItemUpserted{Item: &hubloov1.Item{
		Id: "exec_text", Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "still asking"}},
	}})
	e.waitItem(t, s.GetId(), func(it *hubloov1.Item) bool { return it.GetAgentText().GetText() == "still asking" })
	assert.Equal(t, 1, e.exec.count(), "the agent is not started again while the card waits")
	require.NoError(t, e.waits.Resolve(s.GetId(), cardID, card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: approved()}))
	require.NoError(t, end(t, ended).err)
	run.emit(executor.StateChanged{State: waiting})
	e.exec.next(t)
	assert.Equal(t, "max", e.exec.spec(1).Settings.GetEffort())
}
