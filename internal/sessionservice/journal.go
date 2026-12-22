package sessionservice

import (
	"context"
	"errors"
	"slices"

	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/event"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/importer"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
)

// journal runs the units of work that change the sessions, and publishes the events they journal
// once they are kept, so that a subscriber replaying the journal never misses one. It tells claims
// of the conversations they record, once kept.
type journal struct {
	store  store.Store
	bus    bus.Bus
	claims importer.Claims
}

// work is a unit of work of a user: the repositories of its transaction and the events it
// journals.
type work struct {
	ctx    context.Context //nolint:containedctx // the context of the unit of work, which fn is given
	tx     store.Tx
	userID string
	events []*hubloov1.Event
	// claimed are the conversations the unit of work recorded for sessions of the user.
	claimed []string
}

// run runs fn in a unit of work of userID, then publishes the events fn journaled.
func (j journal) run(ctx context.Context, userID string, fn func(w *work) error) error {
	var (
		events  []*hubloov1.Event
		claimed []string
	)
	err := j.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		w := &work{ctx: ctx, tx: tx, userID: userID}
		if err := fn(w); err != nil {
			return err
		}
		events, claimed = w.events, w.claimed
		return nil
	})
	if err != nil {
		return err //nolint:wrapcheck // the error of fn, or of the store, which says what failed
	}
	for _, e := range events {
		j.bus.Publish(userID, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: e}})
	}
	for _, id := range claimed {
		j.claims.Claimed(ctx, userID, id)
	}
	return nil
}

// claim records the identifier the executor knows the agent of a session by: the one its agent
// started, or the one claimed for it before it starts. The import of the history of another user
// leaves the conversation alone from then on.
func (w *work) claim(sessionID, executorSessionID string, started bool) error {
	record := w.tx.Sessions().ClaimExecutorSessionID
	if started {
		record = w.tx.Sessions().SetExecutorSessionID
	}
	if err := record(w.ctx, w.userID, sessionID, executorSessionID); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	w.claimed = append(w.claimed, executorSessionID)
	return nil
}

// session journals the change of a session, redacted.
func (w *work) session(s *hubloov1.Session) (int64, error) {
	return w.append(&hubloov1.Event{Change: &hubloov1.Event_Session{Session: session.Redact(s)}})
}

// item journals the change of an item.
func (w *work) item(it *hubloov1.Item) (int64, error) {
	return w.append(&hubloov1.Event{Change: &hubloov1.Event_Item{Item: proto.CloneOf(it)}})
}

func (w *work) append(e *hubloov1.Event) (int64, error) {
	seq, err := w.tx.Events().Append(w.ctx, w.userID, e)
	if err != nil {
		return 0, err //nolint:wrapcheck // the error of the event log
	}
	w.events = append(w.events, e)
	return seq, nil
}

// delete deletes a session with its sub-agents, journals that they are, and returns them. Their events
// read as deleted from then on, and are rewritten in the background: rewriting those of a long session
// here would hold the write lock for seconds.
func (w *work) delete(sessionID string) ([]string, error) {
	deleted, err := w.tx.Sessions().Delete(w.ctx, w.userID, sessionID)
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	for _, id := range deleted {
		if _, err := w.append(event.Deleted(id)); err != nil {
			return nil, err
		}
	}
	return deleted, nil
}

// notice adds a notice of the service to the conversation of a session and journals it.
func (w *work) notice(sessionID string, notice *hubloov1.Notice) error {
	it := &hubloov1.Item{SessionId: sessionID, Content: &hubloov1.Item_Notice{Notice: notice}}
	if err := w.tx.Items().Upsert(w.ctx, w.userID, it); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	_, err := w.item(it)
	return err
}

// message adds a message of the user to the conversation of a session, out of the queue and
// given to no agent, and journals it.
func (w *work) message(sessionID string, message *hubloov1.UserMessage) error {
	m := proto.CloneOf(message)
	m.Queued, m.Unacknowledged = false, false
	it := &hubloov1.Item{SessionId: sessionID, Content: &hubloov1.Item_UserMessage{UserMessage: m}}
	if err := w.tx.Items().Upsert(w.ctx, w.userID, it); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	_, err := w.item(it)
	return err
}

// ownItems visits the items of the session's own agent, the newest first, page after page, until
// visit says to stop: the messages of the user are items of that agent, however many items its
// sub-agents wrote since.
func ownItems(
	ctx context.Context, items item.ItemRepository, userID, sessionID string, visit func(*hubloov1.Item) (bool, error),
) error {
	before := int64(0)
	for {
		page, more, err := items.ListAgentPage(ctx, userID, sessionID, "", before, item.MaxPageLimit)
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		for i := len(page) - 1; i >= 0; i-- {
			if goOn, err := visit(page[i]); err != nil || !goOn {
				return err
			}
		}
		if !more || len(page) == 0 {
			return nil
		}
		before = page[0].GetPosition()
	}
}

// untakenItems reads the items of the messages of the user of a session its agent may not have
// taken, still queued or never acknowledged, the oldest first. It reads outside any unit of work: a
// walk of all the items of the session's own agent holds no lock the writes would wait for, and
// the unit of work that acts on them reads each again.
func (s *service) untakenItems(ctx context.Context, userID, sessionID string) ([]string, error) {
	var ids []string
	err := ownItems(ctx, s.items, userID, sessionID, func(it *hubloov1.Item) (bool, error) {
		if m := it.GetUserMessage(); m.GetQueued() || m.GetUnacknowledged() {
			ids = append(ids, it.GetId())
		}
		return true, nil
	})
	slices.Reverse(ids)
	return ids, err
}

// settleGiven records, in a unit of work of its own, that the agent of a session that ended has
// done with the messages it was given.
func (s *service) settleGiven(ctx context.Context, userID, sessionID string) error {
	ids, err := s.untakenItems(ctx, userID, sessionID)
	if err != nil {
		return err
	}
	return s.journal.run(ctx, userID, func(w *work) error { return w.settleGiven(ids) })
}

// current reads again the items under ids, in their order; an item gone is left out.
func (w *work) current(ids []string) ([]*hubloov1.Item, error) {
	items := make([]*hubloov1.Item, 0, len(ids))
	for _, id := range ids {
		it, err := w.tx.Items().Get(w.ctx, w.userID, id)
		if errors.Is(err, item.ErrNotFound) {
			continue
		}
		if err != nil {
			return nil, err //nolint:wrapcheck // the error of the repository
		}
		items = append(items, it)
	}
	return items, nil
}

// withdrawUntaken withdraws the messages of the user among the items under ids, which
// untakenItems read, that an agent that is gone never took, and returns them: those it was given
// but never said it took, when given, and those still in its queue, each the oldest first. They are
// given again to the next agent, in that order, whose items replace them.
func (w *work) withdrawUntaken(ids []string, given bool) (untaken, queued []*hubloov1.UserMessage, err error) {
	items, err := w.current(ids)
	if err != nil {
		return nil, nil, err
	}
	for _, it := range items {
		m := it.GetUserMessage()
		switch {
		case m.GetQueued():
			queued = append(queued, m)
		case given && m.GetUnacknowledged():
			untaken = append(untaken, m)
		default:
			continue
		}
		if err := w.withdraw(it); err != nil {
			return nil, nil, err
		}
	}
	return untaken, queued, nil
}

// settleGiven records that the agent of a session that ended has done with the messages it was
// given among the items under ids, which untakenItems read, taken or not: none is given again to
// the next.
func (w *work) settleGiven(ids []string) error {
	items, err := w.current(ids)
	if err != nil {
		return err
	}
	for _, it := range items {
		if it.GetUserMessage().GetQueued() {
			continue
		}
		if err := w.acknowledge(it); err != nil {
			return err
		}
	}
	return nil
}

// withdrawQueued withdraws, among the items under ids, which untakenItems read, the item of the
// message of the user clientMessageID while it waits in the queue, and tells whether it did.
func (w *work) withdrawQueued(ids []string, clientMessageID string) (bool, error) {
	items, err := w.current(ids)
	if err != nil {
		return false, err
	}
	for _, it := range items {
		if m := it.GetUserMessage(); m.GetQueued() && m.GetClientMessageId() == clientMessageID {
			return true, w.withdraw(it)
		}
	}
	return false, nil
}

// acknowledge records that a message of the user was taken by its agent, and journals it; any
// other item is left as it is.
func (w *work) acknowledge(it *hubloov1.Item) error {
	m := it.GetUserMessage()
	if !m.GetUnacknowledged() {
		return nil
	}
	m.Unacknowledged = false
	if err := w.tx.Items().Upsert(w.ctx, w.userID, it); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	_, err := w.item(it)
	return err
}

// update writes s and journals its change. A session that is not failed has no failure: it is
// dropped as the session leaves the failed state.
func (w *work) update(s *hubloov1.Session) error {
	if s.GetState() != hubloov1.SessionState_SESSION_STATE_FAILED {
		s.Failure = nil
	}
	if err := w.tx.Sessions().Update(w.ctx, w.userID, s); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	_, err := w.session(s)
	return err
}

// updateWritten writes s, which the agent changed for the user to see, as with a question, and
// journals it unread in one event: the read cursor moves to the sequence the event is about to
// take, the next of the user in this unit of work.
func (w *work) updateWritten(s *hubloov1.Session) error {
	cursor, err := w.tx.Events().Cursor(w.ctx, w.userID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the event log
	}
	if err := w.tx.ReadCursors().Wrote(w.ctx, w.userID, s.GetId(), cursor+1); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	s.Unread = true
	return w.update(s)
}

// get reads a session of the user in the unit of work.
func (w *work) get(sessionID string) (*hubloov1.Session, error) {
	return w.tx.Sessions().Get(w.ctx, w.userID, sessionID) //nolint:wrapcheck // the error of the repository
}

// wrote records that the agent of a session wrote something the user has to see, announced by
// the event seq, and journals the session when it becomes unread.
func (w *work) wrote(sessionID string, seq int64) error {
	before, err := w.get(sessionID)
	if err != nil {
		return err
	}
	if err := w.tx.ReadCursors().Wrote(w.ctx, w.userID, sessionID, seq); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if before.GetUnread() {
		return nil
	}
	after, err := w.get(sessionID)
	if err != nil {
		return err
	}
	_, err = w.session(after)
	return err
}
