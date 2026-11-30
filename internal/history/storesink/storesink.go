// Package storesink stores what an import of the history brings in through the units of work of the
// service: each conversation becomes an archived session of the user, its entries the items of the
// session. Each write journals one event, of the session, telling the clients to reload its items
// when they changed, and publishes it once kept.
package storesink

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"sync"

	"github.com/rs/zerolog"
	"go.uber.org/fx"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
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
	log        zerolog.Logger

	mu        sync.Mutex
	machineID string
}

// New returns the Sink that stores the conversations through st, their entries translated by
// translator, and hands their events to publish once kept. A session is shown live while watcher
// says another process writes its conversation.
func New(
	st store.Store, translator history.EntryTranslator, watcher history.Watcher, machines machine.MachineService,
	publish history.Publisher, log zerolog.Logger,
) history.Sink {
	return &sink{store: st, translator: translator, watcher: watcher, machines: machines, publish: publish, log: log}
}

func (s *sink) Imported(ctx context.Context, userID, id string) (history.Imported, bool, error) {
	var (
		kept  history.Imported
		found bool
	)
	err := s.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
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

// ImportConversation creates the session, or empties the one the import owns: a session of the
// conversation the import does not own is the service's, and is left alone.
func (s *sink) ImportConversation(ctx context.Context, userID string, conv history.Conversation) error {
	machineID, err := s.machine(ctx)
	if err != nil {
		return err
	}
	live := s.live(ctx, conv)
	var journal []*hubloov1.Event
	err = s.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		journal = nil
		if err := notDeleted(ctx, tx, userID, conv.ID); err != nil {
			return err
		}
		ses, err := tx.Sessions().GetByExecutorSessionID(ctx, userID, conv.ID)
		switch {
		case errors.Is(err, session.ErrNotFound):
			ses, err = s.create(ctx, tx, userID, machineID, conv)
		case err != nil:
			err = fmt.Errorf("find the session: %w", err)
		default:
			err = reset(ctx, tx, userID, ses, conv)
		}
		if err != nil {
			return err
		}
		if err := tx.Imports().Put(ctx, userID, history.ImportState{
			SessionID: ses.GetId(), Path: conv.Path, Size: conv.Size, Title: conv.Title,
		}); err != nil {
			return fmt.Errorf("keep the import: %w", err)
		}
		e, err := journalSession(ctx, tx, userID, ses, live, true)
		if err != nil {
			return err
		}
		journal = append(journal, e)
		return nil
	})
	if err != nil {
		return fmt.Errorf("import %s: %w", conv.ID, err)
	}
	s.publish(userID, journal)
	return nil
}

func (s *sink) create(ctx context.Context, tx store.Tx, userID, machineID string, conv history.Conversation) (*hubloov1.Session, error) {
	ses := &hubloov1.Session{
		MachineId: machineID,
		Kind:      s.translator.Kind(),
		Title:     conv.Title,
		State:     hubloov1.SessionState_SESSION_STATE_DONE,
		Cwd:       conv.Cwd,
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

// reset empties a session the import owns for its conversation to be imported again.
func reset(ctx context.Context, tx store.Tx, userID string, ses *hubloov1.Session, conv history.Conversation) error {
	if _, err := tx.Imports().Get(ctx, userID, ses.GetId()); err != nil {
		if errors.Is(err, history.ErrImportNotFound) {
			return history.ErrNotImported
		}
		return fmt.Errorf("find the import: %w", err)
	}
	if err := tx.Items().Clear(ctx, userID, ses.GetId()); err != nil {
		return fmt.Errorf("clear the session: %w", err)
	}
	return describe(ctx, tx, userID, ses, conv)
}

// describe writes the description of the conversation into its session.
func describe(ctx context.Context, tx store.Tx, userID string, ses *hubloov1.Session, conv history.Conversation) error {
	ses.Title, ses.Cwd = conv.Title, conv.Cwd
	if err := tx.Sessions().Update(ctx, userID, ses); err != nil {
		return fmt.Errorf("describe the session: %w", err)
	}
	return nil
}

func (s *sink) AppendEntries(ctx context.Context, userID string, conv history.Conversation, entries []history.Entry, cursor history.Cursor) error {
	live := s.live(ctx, conv)
	var journal []*hubloov1.Event
	err := s.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		journal = nil
		ses, state, err := owned(ctx, tx, userID, conv.ID)
		if err != nil {
			return err
		}
		if ses == nil {
			return history.ErrNotImported
		}
		open, err := openCalls(ctx, tx, userID, state.Open)
		if err != nil {
			return err
		}
		items := s.translator.Translate(ses.GetId(), entries, open)
		for _, it := range items {
			if err := tx.Items().Upsert(ctx, userID, it); err != nil {
				return fmt.Errorf("store an item: %w", err)
			}
		}
		state.Cursor, state.Path, state.Size, state.Title = maps.Clone(cursor), conv.Path, conv.Size, conv.Title
		state.Open = map[string]string{}
		for toolUseID, it := range open {
			state.Open[toolUseID] = it.GetId()
		}
		if err := tx.Imports().Put(ctx, userID, state); err != nil {
			return fmt.Errorf("keep the import: %w", err)
		}
		if err := describe(ctx, tx, userID, ses, conv); err != nil {
			return err
		}
		e, err := journalSession(ctx, tx, userID, ses, live, len(entries) > 0)
		if err != nil {
			return err
		}
		journal = append(journal, e)
		return nil
	})
	if err != nil {
		return fmt.Errorf("append to %s: %w", conv.ID, err)
	}
	s.publish(userID, journal)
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
		return fmt.Errorf("deleted by the user: %w", history.ErrNotImported)
	}
	return nil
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
