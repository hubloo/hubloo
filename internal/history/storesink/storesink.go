// Package storesink stores what an import of the history brings in through the units of work of the
// service: each conversation becomes an archived session of the user, its entries the items of the
// session. An import that appends to a conversation, as another process writes it, journals an
// event per item it adds or changes; one that replaces the conversation journals its session with
// its items reset, telling the clients to reload them. Every event is published once kept.
package storesink

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/event"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/inspector"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
)

// Module provides the Sink of the store.
var Module = fx.Module("history.storesink", fx.Provide(New))

type sink struct {
	store      store.Store
	translator history.EntryTranslator
	watcher    history.Watcher
	machines   machine.MachineService
	publish    history.Publisher
	lives      *history.LiveSet
	inspector  inspector.Inspector
	log        zerolog.Logger

	mu        sync.Mutex
	machineID string
}

// New returns the Sink that stores the conversations through st, their entries translated by
// translator, and hands their events to publish once kept. A session is shown live while watcher
// says another process writes its conversation, and its conversation is then kept in lives, so
// that it is shown no longer live once it stops growing. insp stops following a session the sink
// releases.
func New(
	st store.Store, translator history.EntryTranslator, watcher history.Watcher, machines machine.MachineService,
	publish history.Publisher, lives *history.LiveSet, insp inspector.Inspector, log zerolog.Logger,
) history.Sink {
	return &sink{
		store: st, translator: translator, watcher: watcher, machines: machines, publish: publish, lives: lives,
		inspector: insp, log: log,
	}
}

func (s *sink) Imported(ctx context.Context, userID, id string) (history.Imported, bool, error) {
	var (
		kept  history.Imported
		found bool
	)
	err := s.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		// The import of a conversation another user holds is not found: the replacing write that
		// follows takes away what the import made of it.
		if theirs, err := heldByOthers(ctx, tx, userID, id); err != nil || theirs {
			return err
		}
		if err := notDeleted(ctx, tx, userID, id); err != nil {
			return err
		}
		owned, state, err := owned(ctx, tx, userID, id)
		if err != nil || owned == nil {
			return err
		}
		kept, found = history.Imported{Cursor: state.Cursor, Path: state.Path, Size: state.Size, Title: state.Title}, true
		return nil
	})
	if err != nil {
		return history.Imported{}, false, fmt.Errorf("look up the import of %s: %w", id, err)
	}
	return kept, found, nil
}

// Write stores the entries, the cursor and the import state in one unit of work: a replacing
// write creates the session, or empties the one the import owns, and a session of the
// conversation the import does not own is the service's, left alone. The last write of an import
// describes the session and journals it; a replacing write journals the session it creates or
// empties, and the writes in between only add items, which change no session.
//
// A conversation a session of another user holds, or held, is refused whatever the write: it is
// theirs, and must never show up among the sessions and in the search of the user. The session the
// import made of it before, if any, is released.
//
// An import that appends to a conversation imported in full journals each item it stores, in
// every write, so that a client holding the items adds them to those it has. An import that
// replaces the conversation announces its items in bulk: its writes keep a size of zero in the
// import state, and the last write, of this import or of the one that resumes it, journals the
// session with its items reset.
func (s *sink) Write(ctx context.Context, userID string, w history.Write) error {
	conv := w.Conversation
	var machineID string
	if w.Replace {
		var err error
		if machineID, err = s.machine(ctx); err != nil {
			return err
		}
	}
	live := (w.Replace || w.Last) && s.live(ctx, conv)
	// The folder is resolved before the unit of work: a sleeping mount must not hold the writes.
	var cwd string
	if w.Replace || w.Last {
		cwd = s.resolve(ctx, conv)
	}
	var (
		journal   []*hubloov1.Event
		sessionID string
		theirs    bool
	)
	err := s.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		journal, sessionID = nil, ""
		var (
			ses   *hubloov1.Session
			state history.ImportState
			err   error
		)
		if theirs, err = heldByOthers(ctx, tx, userID, conv.ID); err != nil || theirs {
			return err
		}
		if w.Replace {
			ses, err = s.replace(ctx, tx, userID, machineID, conv, cwd)
			state = history.ImportState{SessionID: ses.GetId()}
		} else {
			ses, state, err = owned(ctx, tx, userID, conv.ID)
			if err == nil && ses == nil {
				// A conversation the user deleted since its import started is told apart, so that
				// the import counts it as deleted rather than skipped.
				if err = notDeleted(ctx, tx, userID, conv.ID); err == nil {
					err = history.ErrNotImported
				}
			}
		}
		if err != nil {
			return err
		}
		// A size of zero marks a session created or emptied whose import is not through yet.
		bulk := state.Size == 0
		stored, err := s.keep(ctx, tx, userID, ses, &state, w)
		if err != nil {
			return err
		}
		if !bulk {
			if journal, err = journalItems(ctx, tx, userID, stored); err != nil {
				return err
			}
		}
		switch {
		case w.Last:
			if err := describe(ctx, tx, userID, ses, conv, cwd, lastActivity(ses, conv, w.Entries)); err != nil {
				return err
			}
		case w.Replace:
			// The session was created or emptied: it is journaled at once, as every write of a
			// session, its items reset by the last write of the import.
			bulk = false
		default:
			return nil
		}
		e, err := journalSession(ctx, tx, userID, ses, live, bulk)
		if err != nil {
			return err
		}
		journal, sessionID = append(journal, e), ses.GetId()
		return nil
	})
	if err != nil {
		return fmt.Errorf("import %s: %w", conv.ID, err)
	}
	if theirs {
		if err := s.Release(ctx, userID, conv.ID); err != nil {
			return fmt.Errorf("import %s: %w", conv.ID, err)
		}
		return fmt.Errorf("import %s: held by another user: %w", conv.ID, history.ErrNotImported)
	}
	if sessionID != "" {
		shown := history.LiveConversation{UserID: userID, ID: conv.ID, Path: conv.Path, SessionID: sessionID}
		if live {
			s.lives.Add(shown)
		} else {
			s.lives.Remove(shown)
		}
	}
	s.publish(userID, journal)
	return nil
}

// replace creates the session of the conversation, or empties the one the import owns.
func (s *sink) replace(ctx context.Context, tx store.Tx, userID, machineID string, conv history.Conversation, cwd string) (*hubloov1.Session, error) {
	if err := notDeleted(ctx, tx, userID, conv.ID); err != nil {
		return nil, err
	}
	ses, err := tx.Sessions().GetByExecutorSessionID(ctx, userID, conv.ID)
	switch {
	case errors.Is(err, session.ErrNotFound):
		return s.create(ctx, tx, userID, machineID, conv, cwd)
	case err != nil:
		return nil, fmt.Errorf("find the session: %w", err)
	}
	if _, err := tx.Imports().Get(ctx, userID, ses.GetId()); err != nil {
		if errors.Is(err, history.ErrImportNotFound) {
			return nil, history.ErrNotImported
		}
		return nil, fmt.Errorf("find the import: %w", err)
	}
	if err := tx.Items().Clear(ctx, userID, ses.GetId()); err != nil {
		return nil, fmt.Errorf("clear the session: %w", err)
	}
	return ses, nil
}

// keep stores the items the entries make and the state of the import after them, and returns the
// items stored.
func (s *sink) keep(ctx context.Context, tx store.Tx, userID string, ses *hubloov1.Session, state *history.ImportState, w history.Write) ([]*hubloov1.Item, error) {
	open, err := openCalls(ctx, tx, userID, state.Open)
	if err != nil {
		return nil, err
	}
	stored := s.translator.Translate(ses.GetId(), w.Entries, open)
	for _, it := range stored {
		if err := tx.Items().Upsert(ctx, userID, it); err != nil {
			return nil, fmt.Errorf("store an item: %w", err)
		}
	}
	conv := w.Conversation
	state.Cursor, state.Path, state.Size, state.Title = maps.Clone(w.Cursor), conv.Path, conv.Size, conv.Title
	state.Open = map[string]string{}
	for toolUseID, it := range open {
		state.Open[toolUseID] = it.GetId()
	}
	if err := tx.Imports().Put(ctx, userID, *state); err != nil {
		return nil, fmt.Errorf("keep the import: %w", err)
	}
	return stored, nil
}

func (s *sink) create(ctx context.Context, tx store.Tx, userID, machineID string, conv history.Conversation, cwd string) (*hubloov1.Session, error) {
	ses := &hubloov1.Session{
		MachineId: machineID,
		Kind:      s.translator.Kind(),
		Title:     conv.Title,
		State:     hubloov1.SessionState_SESSION_STATE_DONE,
		Cwd:       cwd,
		Archived:  true,
		Imported:  true,
	}
	if !conv.StartedAt.IsZero() {
		ses.CreateTime = timestamppb.New(conv.StartedAt)
	}
	if !conv.UpdatedAt.IsZero() {
		ses.UpdateTime = timestamppb.New(conv.UpdatedAt)
	}
	if err := tx.Sessions().Create(ctx, userID, ses); err != nil {
		return nil, fmt.Errorf("create the session: %w", err)
	}
	if err := tx.Sessions().SetExecutorSessionID(ctx, userID, ses.GetId(), conv.ID); err != nil {
		return nil, fmt.Errorf("key the session: %w", err)
	}
	return ses, nil
}

// lastActivity is when the conversation was last written: the time of its last entry, else the
// time the session already has. An imported session changes when its conversation did, not when
// the import ran, so that the sessions keep the order of their conversations.
func lastActivity(ses *hubloov1.Session, conv history.Conversation, entries []history.Entry) time.Time {
	at := conv.UpdatedAt
	for _, entry := range entries {
		if entry.Timestamp.After(at) {
			at = entry.Timestamp
		}
	}
	if at.IsZero() {
		return ses.GetUpdateTime().AsTime()
	}
	return at
}

// describe writes the description of the conversation into its session, in the folder cwd, changed
// at at.
func describe(ctx context.Context, tx store.Tx, userID string, ses *hubloov1.Session, conv history.Conversation, cwd string, at time.Time) error {
	ses.Title, ses.Cwd = conv.Title, cwd
	if err := tx.Sessions().UpdateAt(ctx, userID, ses, at); err != nil {
		return fmt.Errorf("describe the session: %w", err)
	}
	return nil
}

// notDeleted refuses, with ErrNotImported, a conversation whose session the user deleted: the
// executor keeps it in its history, and importing it would bring the session back.
func notDeleted(ctx context.Context, tx store.Tx, userID, id string) error {
	deleted, err := tx.Sessions().ConversationDeleted(ctx, userID, id)
	if err != nil {
		return fmt.Errorf("look up a deleted conversation: %w", err)
	}
	if deleted {
		return fmt.Errorf("deleted by the user: %w: %w", history.ErrConversationDeleted, history.ErrNotImported)
	}
	return nil
}

// heldByOthers tells whether a session of another user than userID holds the conversation, or held
// it.
func heldByOthers(ctx context.Context, tx store.Tx, userID, id string) (bool, error) {
	held, err := tx.Sessions().ConversationHeldByOthers(ctx, userID, id)
	if err != nil {
		return false, fmt.Errorf("look up the conversations of the other users: %w", err)
	}
	return held, nil
}

// Release deletes the session as the service deletes one: the inspector stops following it first,
// so that no state of it is journaled after its deletion, then one unit of work deletes it, which
// remembers its conversation as deleted, so that no import of the user brings it back, and
// replaces its events with the one that tells the clients to forget it.
func (s *sink) Release(ctx context.Context, userID, id string) error {
	copied, err := s.copied(ctx, userID, id)
	if err != nil || copied == "" {
		return err
	}
	s.inspector.Unfollow(copied)
	var journal []*hubloov1.Event
	err = s.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		journal = nil
		ses, _, err := owned(ctx, tx, userID, id)
		if err != nil || ses.GetId() != copied {
			// A session gone since leaves nothing to release.
			return err
		}
		ids, err := tx.Sessions().Delete(ctx, userID, copied)
		if err != nil {
			return fmt.Errorf("delete the session: %w", err)
		}
		for _, deleted := range ids {
			if err := tx.Events().Erase(ctx, userID, deleted); err != nil {
				return fmt.Errorf("erase the events of the session: %w", err)
			}
			e := event.Deleted(deleted)
			if _, err := tx.Events().Append(ctx, userID, e); err != nil {
				return fmt.Errorf("journal the deletion: %w", err)
			}
			journal = append(journal, e)
		}
		return nil
	})
	if err != nil {
		return fmt.Errorf("release %s: %w", id, err)
	}
	s.lives.Forget(userID, id)
	s.publish(userID, journal)
	return nil
}

// copied returns the session the import of the user owns of a conversation another user holds or
// held; empty when there is none.
func (s *sink) copied(ctx context.Context, userID, id string) (string, error) {
	var copied string
	err := s.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		copied = ""
		theirs, err := heldByOthers(ctx, tx, userID, id)
		if err != nil || !theirs {
			return err
		}
		ses, _, err := owned(ctx, tx, userID, id)
		copied = ses.GetId()
		return err
	})
	if err != nil {
		return "", fmt.Errorf("release %s: %w", id, err)
	}
	return copied, nil
}

// owned returns the session of the conversation and the state of its import when the import owns
// it, and no session otherwise.
func owned(ctx context.Context, tx store.Tx, userID, id string) (*hubloov1.Session, history.ImportState, error) {
	ses, err := tx.Sessions().GetByExecutorSessionID(ctx, userID, id)
	if errors.Is(err, session.ErrNotFound) {
		return nil, history.ImportState{}, nil
	}
	if err != nil {
		return nil, history.ImportState{}, fmt.Errorf("find the session: %w", err)
	}
	state, err := tx.Imports().Get(ctx, userID, ses.GetId())
	if errors.Is(err, history.ErrImportNotFound) {
		return nil, history.ImportState{}, nil
	}
	if err != nil {
		return nil, history.ImportState{}, fmt.Errorf("find the import: %w", err)
	}
	return ses, state, nil
}

// openCalls reads the items of the tool calls still waiting for their result; one gone since is
// forgotten.
func openCalls(ctx context.Context, tx store.Tx, userID string, ids map[string]string) (map[string]*hubloov1.Item, error) {
	open := make(map[string]*hubloov1.Item, len(ids))
	for toolUseID, itemID := range ids {
		it, err := tx.Items().Get(ctx, userID, itemID)
		if errors.Is(err, item.ErrNotFound) {
			continue
		}
		if err != nil {
			return nil, fmt.Errorf("read an open call: %w", err)
		}
		open[toolUseID] = it
	}
	return open, nil
}

// journalItems journals each item stored, in the order they were stored.
func journalItems(ctx context.Context, tx store.Tx, userID string, items []*hubloov1.Item) ([]*hubloov1.Event, error) {
	events := make([]*hubloov1.Event, 0, len(items))
	for _, it := range items {
		e := &hubloov1.Event{Change: &hubloov1.Event_Item{Item: proto.CloneOf(it)}}
		if _, err := tx.Events().Append(ctx, userID, e); err != nil {
			return nil, fmt.Errorf("journal an item: %w", err)
		}
		events = append(events, e)
	}
	return events, nil
}

// journalSession journals the session as it now is, redacted as every session leaving the
// service, with whether it is live, which the session itself does not keep, and whether its items
// were reset.
func journalSession(ctx context.Context, tx store.Tx, userID string, ses *hubloov1.Session, live, reset bool) (*hubloov1.Event, error) {
	shown := session.Redact(ses)
	shown.IsLive = live
	e := &hubloov1.Event{Change: &hubloov1.Event_Session{Session: shown}, ItemsReset: reset}
	if _, err := tx.Events().Append(ctx, userID, e); err != nil {
		return nil, fmt.Errorf("journal the session: %w", err)
	}
	return e, nil
}

// resolve returns the folder of the conversation through its symbolic links, as the folder of every
// session: the executor recorded it as it was given. The agent of the session, once relaunched,
// looks its conversation up in the folder it was recorded in, which the executor finds again in the
// conversation itself. A folder that takes too long to resolve is kept as given.
func (s *sink) resolve(ctx context.Context, conv history.Conversation) string {
	cwd, ok := session.ResolveFolderWithin(ctx, conv.Cwd, session.FolderTimeout)
	if !ok && ctx.Err() == nil {
		s.log.Warn().Str("conversation", conv.ID).Msg("the folder of a conversation takes too long to resolve")
	}
	return cwd
}

// live tells whether another process writes the conversation; a conversation the watcher cannot
// tell about is not.
func (s *sink) live(ctx context.Context, conv history.Conversation) bool {
	live, err := s.watcher.IsLive(ctx, conv)
	if err != nil {
		s.log.Debug().Err(err).Str("conversation", conv.ID).Msg("tell whether a conversation is live")
		return false
	}
	return live
}

// machine returns the identifier of this machine, read once.
func (s *sink) machine(ctx context.Context) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.machineID != "" {
		return s.machineID, nil
	}
	m, err := s.machines.Get(ctx)
	if err != nil {
		return "", fmt.Errorf("read the machine: %w", err)
	}
	s.machineID = m.GetId()
	return s.machineID, nil
}
