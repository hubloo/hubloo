// Package admin administers the people of the service, for the routes of the socket alone: it
// lists them with their keys and removes them (docs/remote.md).
package admin

import (
	"context"
	"errors"
	"fmt"

	"github.com/rs/zerolog"
	"go.uber.org/fx"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/pairing"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/stream"
	"github.com/hubloo/hubloo/internal/user"
)

// Module provides the Admin.
var Module = fx.Module("admin", fx.Provide(NewAdmin))

// Admin administers the people of the service.
type Admin interface {
	// ListUsers returns the people of the service with their keys, the default user first.
	ListUsers(ctx context.Context) ([]*hubloov1.AdminUser, error)
	// RemoveUser cancels the pending codes of a person, revokes their keys, closes their streams,
	// deletes their sessions as a deleted session is deleted, its agent stopped, deletes their keys,
	// which may pair again, deletes the sessions started meanwhile, then removes the person.
	// user.ErrNotFound for an unknown person, user.ErrDefaultUser for the default user. Given again
	// after a failure, it goes on where it stopped.
	RemoveUser(ctx context.Context, userID string) error
}

type admin struct {
	pairings pairing.Pairing
	users    user.UserRepository
	keys     user.KeyRepository
	sessions sessionservice.SessionService
	events   stream.Stream
	log      zerolog.Logger
}

// NewAdmin returns the Admin of the people of users, their pairing codes in pairings, their keys
// in keys, their sessions in sessions and their streams in events.
func NewAdmin(
	pairings pairing.Pairing, users user.UserRepository, keys user.KeyRepository, sessions sessionservice.SessionService,
	events stream.Stream, log zerolog.Logger,
) Admin {
	return &admin{pairings: pairings, users: users, keys: keys, sessions: sessions, events: events, log: log}
}

func (a *admin) ListUsers(ctx context.Context) ([]*hubloov1.AdminUser, error) {
	// The default user is listed even before the socket served it once.
	if _, err := a.users.EnsureDefault(ctx); err != nil {
		return nil, fmt.Errorf("ensure the default user: %w", err)
	}
	people, err := a.users.List(ctx)
	if err != nil {
		return nil, fmt.Errorf("list the people: %w", err)
	}
	listed := make([]*hubloov1.AdminUser, 0, len(people))
	for _, person := range people {
		keys, err := a.keys.List(ctx, person.ID)
		if err != nil {
			return nil, fmt.Errorf("list the keys of a person: %w", err)
		}
		adminUser := &hubloov1.AdminUser{User: &hubloov1.User{Id: person.ID, Name: person.Name}}
		for _, key := range keys {
			adminUser.Keys = append(adminUser.Keys, UserKey(key))
		}
		listed = append(listed, adminUser)
	}
	return listed, nil
}

// UserKey is key as the API carries it.
func UserKey(key *user.Key) *hubloov1.UserKey {
	out := &hubloov1.UserKey{KeyId: key.ID, PublicKey: key.PublicKey, CreateTime: timestamppb.New(key.CreateTime)}
	if !key.LastUsedTime.IsZero() {
		out.LastUsedTime = timestamppb.New(key.LastUsedTime)
	}
	return out
}

func (a *admin) RemoveUser(ctx context.Context, userID string) error {
	def, err := a.users.EnsureDefault(ctx)
	if err != nil {
		return fmt.Errorf("ensure the default user: %w", err)
	}
	if def.ID == userID {
		return user.ErrDefaultUser
	}
	if _, err := a.users.Get(ctx, userID); err != nil {
		return fmt.Errorf("find the person: %w", err)
	}
	// Their access goes first, so that nothing new starts while their sessions go.
	if err := a.pairings.CancelUser(ctx, userID); err != nil {
		return fmt.Errorf("cancel the codes of the person: %w", err)
	}
	if err := a.keys.RevokeAll(ctx, userID); err != nil {
		return fmt.Errorf("revoke the keys of the person: %w", err)
	}
	a.events.Disconnect(userID)
	deleted, err := a.deleteSessions(ctx, userID)
	if err != nil {
		return err
	}
	if err := a.keys.DeleteAll(ctx, userID); err != nil {
		return fmt.Errorf("delete the keys of the person: %w", err)
	}
	// A request checked before the keys went may have started a session meanwhile: deleting the
	// sessions again narrows that window, since no new request of the person is let in any more,
	// though one already in flight may still land after it.
	late, err := a.deleteSessions(ctx, userID)
	if err != nil {
		return err
	}
	deleted += late
	if err := a.users.Remove(ctx, userID); err != nil {
		return fmt.Errorf("remove the person: %w", err)
	}
	a.log.Info().Str("user_id", userID).Int("sessions", deleted).Msg("removed a person")
	return nil
}

// deleteSessions deletes every session of the user, each sub-agent with the session it belongs to,
// and returns how many it deleted.
func (a *admin) deleteSessions(ctx context.Context, userID string) (int, error) {
	var top []string
	req := &hubloov1.ListSessionsRequest{IncludeArchived: true, PageSize: session.MaxPageLimit}
	for {
		page, err := a.sessions.List(ctx, userID, req)
		if err != nil {
			return 0, fmt.Errorf("list the sessions of the person: %w", err)
		}
		for _, s := range page.GetSessions() {
			if s.GetParentSessionId() == "" {
				top = append(top, s.GetId())
			}
		}
		if page.GetNextPageToken() == "" {
			break
		}
		req.PageToken = page.GetNextPageToken()
	}
	for _, sessionID := range top {
		err := a.sessions.Delete(ctx, userID, &hubloov1.DeleteSessionRequest{SessionId: sessionID})
		if err != nil && !errors.Is(err, session.ErrNotFound) {
			return 0, fmt.Errorf("delete a session of the person: %w", err)
		}
	}
	return len(top), nil
}
