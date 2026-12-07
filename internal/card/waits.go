package card

import (
	"errors"
	"fmt"
	"maps"
	"slices"
	"sync"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Outcome is how a card that asks ended.
type Outcome struct {
	// State is ANSWERED, DECLINED or CANCELLED.
	State hubloov1.CardState
	// Answer is what the user answered, once ANSWERED.
	Answer *hubloov1.CardAnswer
	// Comment is the reason the user gave, as for a decline: Cards stores it as the comment of the
	// answer of the card (Card.Answer.Comment), where the tool reads it.
	Comment string
}

// Waits holds the cards that ask, by session, while their tool waits for the answer. The tools
// open and close the waits, and the session service resolves them as the user answers: both share
// the one Waits the module provides.
type Waits struct {
	mu       sync.Mutex
	sessions map[string]map[string]*wait
	// abandoned tells that the service stops: no answer comes any more.
	abandoned bool
}

// wait is the tool waiting for the answer to one card.
type wait struct {
	check   func(*hubloov1.CardAnswer) error
	outcome chan Outcome
}

// NewWaits returns Waits without any.
func NewWaits() *Waits {
	return &Waits{sessions: map[string]map[string]*wait{}}
}

// Open registers that the card cardID of the session sessionID waits, and returns the channel its
// outcome comes on. check, which may be nil, runs on every answer Resolve receives but one the user
// typed.
//
// The channel receives at most one outcome and is never closed: the waiter also selects on its
// context, and once it gave up, Close then a receive that does not block tell whether an outcome
// came first.
func (w *Waits) Open(sessionID, cardID string, check func(*hubloov1.CardAnswer) error) <-chan Outcome {
	w.mu.Lock()
	defer w.mu.Unlock()
	cards, ok := w.sessions[sessionID]
	if !ok {
		cards = map[string]*wait{}
		w.sessions[sessionID] = cards
	}
	// The channel holds the outcome, so Resolve never blocks on a tool that stopped receiving.
	pending := &wait{check: check, outcome: make(chan Outcome, 1)}
	cards[cardID] = pending
	return pending.outcome
}

// Close forgets the wait of a card, without an outcome: the tool closes it once it stops waiting.
// No outcome comes on its channel after Close returns.
func (w *Waits) Close(sessionID, cardID string) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.remove(sessionID, cardID)
}

// Resolve ends the wait of a card with o. It fails with ErrCardNotWaiting when the card does not
// wait, and with ErrInvalidAnswer when the check of the card refuses the answer of an ANSWERED
// outcome, other than a typed one: the card then keeps waiting. An error of the check that
// already wraps ErrInvalidAnswer is returned as it is.
func (w *Waits) Resolve(sessionID, cardID string, o Outcome) error {
	pending := w.find(sessionID, cardID)
	if pending == nil {
		return ErrCardNotWaiting
	}
	_, typed := o.Answer.GetAnswer().(*hubloov1.CardAnswer_Text)
	if o.State == hubloov1.CardState_CARD_STATE_ANSWERED && !typed && pending.check != nil {
		// The check runs unlocked: it is the code of a kind, and the waits of every session share
		// the lock.
		if err := pending.check(o.Answer); err != nil {
			if errors.Is(err, ErrInvalidAnswer) {
				return err
			}
			return fmt.Errorf("%w: %s", ErrInvalidAnswer, err.Error())
		}
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	// The card may have ended, or waited again, while the check ran.
	if w.sessions[sessionID][cardID] != pending {
		return ErrCardNotWaiting
	}
	w.remove(sessionID, cardID)
	pending.outcome <- o
	return nil
}

// Abandon tells the waiters that the service stops, before it stops their tools: a wait that ends
// without an outcome from then on leaves its card as it stands, waiting, for the next start of the
// service to find it lost, as after a crash.
func (w *Waits) Abandon() {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.abandoned = true
}

// Abandoned tells whether the service stops, its waits abandoned.
func (w *Waits) Abandoned() bool {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.abandoned
}

// Waiting returns the ids of the cards of a session that wait, sorted.
func (w *Waits) Waiting(sessionID string) []string {
	w.mu.Lock()
	defer w.mu.Unlock()
	return slices.Sorted(maps.Keys(w.sessions[sessionID]))
}

func (w *Waits) find(sessionID, cardID string) *wait {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.sessions[sessionID][cardID]
}

// remove forgets the wait of a card, and the session once none of its cards waits; the caller
// holds the lock.
func (w *Waits) remove(sessionID, cardID string) {
	cards := w.sessions[sessionID]
	delete(cards, cardID)
	if len(cards) == 0 {
		delete(w.sessions, sessionID)
	}
}
