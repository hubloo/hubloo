package card_test

import (
	"errors"
	"fmt"
	"sync"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// approvalsOnly is the check of a card that takes only an approval.
func approvalsOnly(a *hubloov1.CardAnswer) error {
	if a.GetApproval() == nil {
		return errors.New("the answer is not an approval")
	}
	return nil
}

// released tells whether outcomes holds an outcome, without waiting.
func released(outcomes <-chan card.Outcome) bool {
	select {
	case <-outcomes:
		return true
	default:
		return false
	}
}

func TestResolveReleasesTheWaiter(t *testing.T) {
	waits := card.NewWaits()
	outcomes := waits.Open("ses_1", "crd_1", approvalsOnly)
	answer := approval()
	resolved := make(chan error, 1)

	go func() {
		resolved <- waits.Resolve("ses_1", "crd_1", card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: answer})
	}()
	got := <-outcomes

	require.NoError(t, <-resolved)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, got.State)
	assert.Same(t, answer, got.Answer)
	assert.Empty(t, waits.Waiting("ses_1"))
}

func TestResolveRefusesAnAnswerTheCheckRefuses(t *testing.T) {
	waits := card.NewWaits()
	outcomes := waits.Open("ses_1", "crd_1", approvalsOnly)
	choice := &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Choice{Choice: &hubloov1.ChoiceAnswer{}}}

	err := waits.Resolve("ses_1", "crd_1", card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: choice})

	require.ErrorIs(t, err, card.ErrInvalidAnswer)
	assert.Contains(t, err.Error(), "the answer is not an approval")
	assert.False(t, released(outcomes))
	assert.Equal(t, []string{"crd_1"}, waits.Waiting("ses_1"))
	require.NoError(t, waits.Resolve("ses_1", "crd_1", card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: approval()}))
	assert.True(t, released(outcomes))
}

func TestResolveDoesNotDoubleTheCodeOfAnInvalidAnswer(t *testing.T) {
	waits := card.NewWaits()
	waits.Open("ses_1", "crd_1", func(*hubloov1.CardAnswer) error {
		return fmt.Errorf("%w: not an approval", card.ErrInvalidAnswer)
	})

	err := waits.Resolve("ses_1", "crd_1", card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: approval()})

	require.ErrorIs(t, err, card.ErrInvalidAnswer)
	assert.Equal(t, "INVALID_ANSWER: not an approval", err.Error())
}

func TestResolveChecksNeitherATypedAnswerNorAnEndWithoutAnswer(t *testing.T) {
	outcomes := []card.Outcome{
		{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Text{Text: "later"}}},
		{State: hubloov1.CardState_CARD_STATE_DECLINED, Comment: "not now"},
		{State: hubloov1.CardState_CARD_STATE_CANCELLED},
	}
	for _, o := range outcomes {
		t.Run(o.State.String(), func(t *testing.T) {
			waits := card.NewWaits()
			waiter := waits.Open("ses_1", "crd_1", approvalsOnly)

			require.NoError(t, waits.Resolve("ses_1", "crd_1", o))

			assert.Equal(t, o, <-waiter)
		})
	}
}

func TestResolveAfterCloseIsNotWaiting(t *testing.T) {
	waits := card.NewWaits()
	outcomes := waits.Open("ses_1", "crd_1", nil)

	waits.Close("ses_1", "crd_1")
	err := waits.Resolve("ses_1", "crd_1", card.Outcome{State: hubloov1.CardState_CARD_STATE_CANCELLED})

	require.ErrorIs(t, err, card.ErrCardNotWaiting)
	assert.False(t, released(outcomes))
	assert.Empty(t, waits.Waiting("ses_1"))
}

func TestResolveIsNotWaitingOnceTheWaitClosesDuringTheCheck(t *testing.T) {
	waits := card.NewWaits()
	outcomes := waits.Open("ses_1", "crd_1", func(*hubloov1.CardAnswer) error {
		waits.Close("ses_1", "crd_1")
		return nil
	})

	err := waits.Resolve("ses_1", "crd_1", card.Outcome{State: hubloov1.CardState_CARD_STATE_ANSWERED, Answer: approval()})

	require.ErrorIs(t, err, card.ErrCardNotWaiting)
	assert.False(t, released(outcomes))
	assert.Empty(t, waits.Waiting("ses_1"))
}

func TestResolveReleasesOnlyOnce(t *testing.T) {
	waits := card.NewWaits()
	waits.Open("ses_1", "crd_1", nil)
	declined := card.Outcome{State: hubloov1.CardState_CARD_STATE_DECLINED}

	require.NoError(t, waits.Resolve("ses_1", "crd_1", declined))

	require.ErrorIs(t, waits.Resolve("ses_1", "crd_1", declined), card.ErrCardNotWaiting)
	require.ErrorIs(t, waits.Resolve("ses_1", "crd_2", declined), card.ErrCardNotWaiting)
	require.ErrorIs(t, waits.Resolve("ses_2", "crd_1", declined), card.ErrCardNotWaiting)
}

func TestWaitingListsTheSessionsCards(t *testing.T) {
	waits := card.NewWaits()
	var wg sync.WaitGroup
	for i := range 20 {
		wg.Go(func() {
			cardID := fmt.Sprintf("crd_%02d", i)
			waits.Open("ses_1", cardID, nil)
			waits.Open("ses_2", cardID, nil)
			_ = waits.Waiting("ses_1")
			if i%2 == 1 {
				waits.Close("ses_1", cardID)
				assert.NoError(t, waits.Resolve("ses_2", cardID, card.Outcome{State: hubloov1.CardState_CARD_STATE_CANCELLED}))
			}
		})
	}
	wg.Wait()

	want := make([]string, 0, 10)
	for i := 0; i < 20; i += 2 {
		want = append(want, fmt.Sprintf("crd_%02d", i))
	}
	assert.Equal(t, want, waits.Waiting("ses_1"))
	assert.Equal(t, want, waits.Waiting("ses_2"))
	assert.Empty(t, waits.Waiting("ses_3"))
}

func TestWaitsAreAbandonedOnceTheServiceStops(t *testing.T) {
	waits := card.NewWaits()
	waits.Open("ses_1", "crd_1", nil)
	require.False(t, waits.Abandoned())

	waits.Abandon()

	assert.True(t, waits.Abandoned())
	assert.Equal(t, []string{"crd_1"}, waits.Waiting("ses_1"), "an abandoned wait is still the waiter's to close")
}
