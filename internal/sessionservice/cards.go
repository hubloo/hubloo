package sessionservice

import (
	"context"
	"errors"
	"fmt"

	"github.com/rs/zerolog"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/workspace"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// cards shows the cards of the tools of the agents. A card is an item of its session, which the
// repository of the cards indexes, journaled as any item. Like the updater it needs no executor:
// the executors need the tools, which need it. It shares its waits with the session service, which
// resolves them as the user answers.
type cards struct {
	journal journal
	waits   *card.Waits
	git     workspace.GitRepository
	log     zerolog.Logger
	// sessionAssetBytes is the most bytes the assets of a session hold together.
	sessionAssetBytes int64
}

// NewCards returns the Cards the tools of the agents show their cards with. The cards that ask wait
// on waits, which the session service resolves with the answers of the user; the sites read the
// changes of the worksites through git.
func NewCards(s store.Store, b bus.Bus, waits *card.Waits, git workspace.GitRepository, log zerolog.Logger) card.Cards {
	return &cards{
		journal: journal{store: s, bus: b}, waits: waits, git: git, log: log, sessionAssetBytes: card.MaxSessionAssetBytes,
	}
}

func (c *cards) Site(ctx context.Context, inv agenttools.Invocation) (card.Site, error) {
	var folder string
	err := c.journal.store.Read(ctx, func(ctx context.Context, tx store.Tx) error {
		sess, err := tx.Sessions().Get(ctx, inv.UserID, inv.SessionID)
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		folder = workingFolder(sess)
		return nil
	})
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the store
	}
	return &site{cards: c, userID: inv.UserID, sessionID: inv.SessionID, folder: folder}, nil
}

func (c *cards) Show(ctx context.Context, inv agenttools.Invocation, d card.Draft) (*hubloov1.Card, error) {
	shown, err := drafted(inv, d, hubloov1.CardState_CARD_STATE_SHOWN)
	if err != nil {
		return nil, err
	}
	err = c.journal.run(ctx, inv.UserID, func(w *work) error {
		rec, err := w.keyed(inv.SessionID, d.Key)
		if err != nil {
			return err
		}
		shown.CardId = rec.CardID
		seq, err := w.putCard(&rec, shown)
		if err != nil {
			return err
		}
		return w.wrote(inv.SessionID, seq)
	})
	if err != nil {
		return nil, err
	}
	c.log.Debug().Str("session_id", inv.SessionID).Str("card_id", shown.GetCardId()).Str("tool", shown.GetToolName()).
		Msg("card shown")
	return shown, nil
}

func (c *cards) Ask(
	ctx context.Context, inv agenttools.Invocation, d card.Draft, check func(*hubloov1.CardAnswer) error,
) (*hubloov1.Card, error) {
	// A key would let a later card replace this one while the agent waits for its answer.
	if d.Key != "" {
		return nil, fmt.Errorf("%w: a card that asks takes no key", agenttools.ErrInvalidInput)
	}
	asked, err := drafted(inv, d, hubloov1.CardState_CARD_STATE_WAITING)
	if err != nil {
		return nil, err
	}
	if asked.CardId, err = id.New("crd"); err != nil {
		return nil, err //nolint:wrapcheck // the error of the kit
	}
	rec := card.Record{SessionID: inv.SessionID, CardID: asked.GetCardId()}
	// The wait opens before the session says it waits, so that what the agent reports meanwhile
	// keeps it waiting (service.state).
	outcome := c.waits.Open(inv.SessionID, rec.CardID, check)
	err = c.journal.run(ctx, inv.UserID, func(w *work) error {
		seq, err := w.putCard(&rec, asked)
		if err != nil {
			return err
		}
		sess, err := w.get(inv.SessionID)
		if err != nil {
			return err
		}
		next := nextState(sess.GetState(), hubloov1.SessionState_SESSION_STATE_WAITING)
		if next == sess.GetState() {
			return w.wrote(inv.SessionID, seq)
		}
		sess.State = next
		return w.updateWritten(sess)
	})
	if err != nil {
		c.waits.Close(inv.SessionID, rec.CardID)
		return nil, err
	}
	log := c.log.With().Str("session_id", inv.SessionID).Str("card_id", rec.CardID).Logger()
	log.Debug().Str("tool", asked.GetToolName()).Msg("card waits for the user")
	o, came := c.wait(ctx, inv.SessionID, rec.CardID, outcome)
	endCard(asked, o)
	if !came && c.waits.Abandoned() {
		// The service stops, which ends the call: the card stays waiting, for the next start to
		// find it lost and to give the agent it starts the messages queued behind it.
		log.Debug().Msg("card left waiting as the service stops")
		return asked, nil
	}
	// The card ends even once the call is cancelled.
	err = c.journal.run(context.WithoutCancel(ctx), inv.UserID, func(w *work) error {
		if err := w.putEnded(&rec, asked); err != nil {
			return err
		}
		// The agent goes on with its turn once the user answered, which its executor still reports
		// as at work. A cancel, or the end of the call, comes with the stop of the turn: the run
		// says what the session does then, whichever of the two lands first.
		answered := asked.GetState() == hubloov1.CardState_CARD_STATE_ANSWERED ||
			asked.GetState() == hubloov1.CardState_CARD_STATE_DECLINED
		if !answered {
			return nil
		}
		select {
		case <-ctx.Done():
			return nil
		default:
			return w.backToWork(inv.SessionID, c.waits)
		}
	})
	if errors.Is(err, item.ErrNotFound) || errors.Is(err, session.ErrNotFound) {
		// The session was deleted while the card waited, which cancels it: nothing is left to keep.
		log.Debug().Str("state", asked.GetState().String()).Msg("card of a deleted session ended")
		return asked, nil
	}
	if err != nil {
		log.Error().Err(err).Str("state", asked.GetState().String()).Msg("record how a card ended")
		// The card was shown: its tool keeps its assets.
		return asked, err
	}
	log.Debug().Str("state", asked.GetState().String()).Msg("card ended")
	return asked, nil
}

func (c *cards) Discard(ctx context.Context, inv agenttools.Invocation, assetIDs []string) {
	log := c.log.With().Str("session_id", inv.SessionID).Int("assets", len(assetIDs)).Logger()
	err := c.journal.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		return tx.Cards().DeleteAssets(ctx, inv.UserID, inv.SessionID, assetIDs) //nolint:wrapcheck // the error of the repository
	})
	if err != nil {
		log.Error().Err(err).Msg("delete the assets of a card not shown")
		return
	}
	log.Debug().Msg("assets of a card not shown deleted")
}

// wait waits for the outcome of a card, or for ctx to end, which cancels the card, and tells
// whether an outcome came. The wait is closed once it returns: an outcome that came as ctx ended
// wins over the cancel.
func (c *cards) wait(ctx context.Context, sessionID, cardID string, outcome <-chan card.Outcome) (card.Outcome, bool) {
	select {
	case o := <-outcome:
		return o, true
	case <-ctx.Done():
	}
	c.waits.Close(sessionID, cardID)
	select {
	case o := <-outcome:
		return o, true
	default:
		return card.Outcome{State: hubloov1.CardState_CARD_STATE_CANCELLED}, false
	}
}

// drafted returns the card of d as the tool of inv shows it, in state.
func drafted(inv agenttools.Invocation, d card.Draft, state hubloov1.CardState) (*hubloov1.Card, error) {
	c, err := d.Card()
	if err != nil {
		return nil, err //nolint:wrapcheck // says what the draft lacks
	}
	c.ToolName, c.State, c.ComponentVersion = inv.Tool, state, card.ComponentVersion
	return c, nil
}

// endCard records in c how its wait ended: its state and, once the user answered or declined it, the
// answer, with the reason the user gave as its comment, and its time. An outcome no card ends in
// cancels it, so that no card stays waiting for an answer nothing waits for.
func endCard(c *hubloov1.Card, o card.Outcome) {
	switch o.State {
	case hubloov1.CardState_CARD_STATE_ANSWERED:
		c.Answer = proto.CloneOf(o.Answer)
		if c.Answer == nil {
			c.Answer = &hubloov1.CardAnswer{}
		}
	case hubloov1.CardState_CARD_STATE_DECLINED:
		c.Answer = &hubloov1.CardAnswer{}
	case hubloov1.CardState_CARD_STATE_CANCELLED, hubloov1.CardState_CARD_STATE_LOST:
		c.State = o.State
		return
	case hubloov1.CardState_CARD_STATE_UNSPECIFIED, hubloov1.CardState_CARD_STATE_SHOWN,
		hubloov1.CardState_CARD_STATE_WAITING:
		c.State = hubloov1.CardState_CARD_STATE_CANCELLED
		return
	}
	c.State = o.State
	if o.Comment != "" {
		c.Answer.Comment = o.Comment
	}
	c.AnswerTime = timestamppb.Now()
}

// keyed returns the index of the card a session shows under key, whose item a new card replaces;
// for no key, or a key no card holds, the index of a new card, without an item. A card withdrawn,
// as by a rewind, loses its item: it shows again after what came since, never in its old place.
func (w *work) keyed(sessionID, key string) (card.Record, error) {
	var (
		rec card.Record
		err = card.ErrCardNotFound
	)
	if key != "" {
		rec, err = w.tx.Cards().ByKey(w.ctx, w.userID, sessionID, key)
	}
	if errors.Is(err, card.ErrCardNotFound) {
		cardID, err := id.New("crd")
		if err != nil {
			return card.Record{}, err //nolint:wrapcheck // the error of the kit
		}
		return card.Record{SessionID: sessionID, CardID: cardID, Key: key}, nil
	}
	if err != nil {
		return card.Record{}, err //nolint:wrapcheck // the error of the repository
	}
	it, err := w.tx.Items().Get(w.ctx, w.userID, rec.ItemID)
	switch {
	case errors.Is(err, item.ErrNotFound), err == nil && it.GetContent() == nil:
		rec.ItemID = ""
	case err != nil:
		return card.Record{}, err //nolint:wrapcheck // the error of the repository
	}
	return rec, nil
}

// putCard keeps c as the content of the item of the card rec indexes, a new item when rec has none,
// indexes the card under its state, and journals the item; it returns the sequence of its event.
func (w *work) putCard(rec *card.Record, c *hubloov1.Card) (int64, error) {
	it := &hubloov1.Item{Id: rec.ItemID, SessionId: rec.SessionID, Content: &hubloov1.Item_Card{Card: c}}
	if err := w.tx.Items().Upsert(w.ctx, w.userID, it); err != nil {
		return 0, err //nolint:wrapcheck // the error of the repository
	}
	rec.ItemID, rec.State = it.GetId(), c.GetState()
	if err := w.tx.Cards().Put(w.ctx, w.userID, *rec); err != nil {
		return 0, err //nolint:wrapcheck // the error of the repository
	}
	return w.item(it)
}

// putEnded keeps how a card that asked ended: as the content of its item, and in its index. An
// item a rewind withdrew while the card waited stays withdrawn, the card ending in its index alone;
// an item gone with its session fails with item.ErrNotFound.
func (w *work) putEnded(rec *card.Record, c *hubloov1.Card) error {
	it, err := w.tx.Items().Get(w.ctx, w.userID, rec.ItemID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if it.GetContent() == nil {
		rec.State = c.GetState()
		return w.tx.Cards().Put(w.ctx, w.userID, *rec) //nolint:wrapcheck // the error of the repository
	}
	_, err = w.putCard(rec, c)
	return err
}

// backToWork sets a session waiting back to work once no card of its waits, nor any question of its
// agent.
func (w *work) backToWork(sessionID string, waits *card.Waits) error {
	if len(waits.Waiting(sessionID)) > 0 {
		return nil
	}
	sess, err := w.get(sessionID)
	if err != nil {
		return err
	}
	if sess.GetState() != hubloov1.SessionState_SESSION_STATE_WAITING || len(sess.GetPendingPermissions()) > 0 {
		return nil
	}
	sess.State = hubloov1.SessionState_SESSION_STATE_WORKING
	return w.update(sess)
}
