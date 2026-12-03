package admin_test

import (
	"bytes"
	"context"
	"errors"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/admin"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/pairing"
	pairingmocks "github.com/hubloo/hubloo/internal/pairing/mocks"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	sessionmocks "github.com/hubloo/hubloo/internal/sessionservice/mocks"
	"github.com/hubloo/hubloo/internal/stream"
	streammocks "github.com/hubloo/hubloo/internal/stream/mocks"
	"github.com/hubloo/hubloo/internal/user"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

// fixture is an Admin over real users and mocks of the rest.
type fixture struct {
	admin    admin.Admin
	pairings *pairingmocks.Pairing
	users    user.UserRepository
	keys     *usermocks.KeyRepository
	sessions *sessionmocks.SessionService
	events   *streammocks.Stream
	logs     *bytes.Buffer
}

func newFixture(t *testing.T) *fixture {
	t.Helper()
	f := &fixture{
		pairings: pairingmocks.NewPairing(t),
		users:    usersqlite.New(sqlitetest.Open(t)),
		keys:     usermocks.NewKeyRepository(t),
		sessions: sessionmocks.NewSessionService(t),
		events:   streammocks.NewStream(t),
		logs:     &bytes.Buffer{},
	}
	f.admin = admin.NewAdmin(f.pairings, f.users, f.keys, f.sessions, f.events, zerolog.New(f.logs))
	return f
}

// antoine creates the default user, then a person named antoine.
func (f *fixture) antoine(t *testing.T) *user.User {
	t.Helper()
	_, err := f.users.EnsureDefault(t.Context())
	require.NoError(t, err)
	created, err := f.users.Create(t.Context(), "antoine")
	require.NoError(t, err)
	return created
}

func TestListUsersListsThePeopleWithTheirKeys(t *testing.T) {
	f := newFixture(t)
	antoine := f.antoine(t)
	def, err := f.users.EnsureDefault(t.Context())
	require.NoError(t, err)
	created, used := time.Unix(1_764_769_200, 0).UTC(), time.Unix(1_764_769_260, 0).UTC()
	f.keys.EXPECT().List(mock.Anything, def.ID).Return(nil, nil)
	f.keys.EXPECT().List(mock.Anything, antoine.ID).Return([]*user.Key{
		{ID: "k1", UserID: antoine.ID, PublicKey: []byte{1}, CreateTime: created, LastUsedTime: used},
		{ID: "k2", UserID: antoine.ID, PublicKey: []byte{2}, CreateTime: created},
	}, nil)

	got, err := f.admin.ListUsers(t.Context())

	require.NoError(t, err)
	want := []*hubloov1.AdminUser{
		{User: &hubloov1.User{Id: def.ID, Name: user.DefaultName}},
		{User: &hubloov1.User{Id: antoine.ID, Name: "antoine"}, Keys: []*hubloov1.UserKey{
			{KeyId: "k1", PublicKey: []byte{1}, CreateTime: timestamppb.New(created), LastUsedTime: timestamppb.New(used)},
			{KeyId: "k2", PublicKey: []byte{2}, CreateTime: timestamppb.New(created)},
		}},
	}
	require.Len(t, got, len(want))
	for i := range want {
		assert.True(t, proto.Equal(want[i], got[i]), "%v", got[i])
	}
}

func TestListUsersListsTheDefaultUserOnAFreshService(t *testing.T) {
	f := newFixture(t)
	f.keys.EXPECT().List(mock.Anything, mock.Anything).Return(nil, nil)

	got, err := f.admin.ListUsers(t.Context())

	require.NoError(t, err)
	require.Len(t, got, 1)
	assert.Equal(t, user.DefaultName, got[0].GetUser().GetName())
}

func TestListUsersFailsWhenItsPiecesFail(t *testing.T) {
	disk := errors.New("disk")
	f := newFixture(t)
	f.keys.EXPECT().List(mock.Anything, mock.Anything).Return(nil, disk)
	_, err := f.admin.ListUsers(t.Context())
	require.ErrorIs(t, err, disk)

	users := usermocks.NewUserRepository(t)
	users.EXPECT().EnsureDefault(mock.Anything).Return(nil, disk).Once()
	a := admin.NewAdmin(f.pairings, users, f.keys, f.sessions, f.events, zerolog.Nop())
	_, err = a.ListUsers(t.Context())
	require.ErrorIs(t, err, disk)

	users.EXPECT().EnsureDefault(mock.Anything).Return(&user.User{ID: "usr_01"}, nil).Once()
	users.EXPECT().List(mock.Anything).Return(nil, disk).Once()
	_, err = a.ListUsers(t.Context())
	require.ErrorIs(t, err, disk)
}

func TestRemoveUserTakesEverythingOfThePersonAway(t *testing.T) {
	f := newFixture(t)
	antoine := f.antoine(t)
	var steps []string
	f.pairings.EXPECT().CancelUser(mock.Anything, antoine.ID).RunAndReturn(func(_ context.Context, _ string) error {
		steps = append(steps, "cancel the codes")
		return nil
	})
	f.keys.EXPECT().RevokeAll(mock.Anything, antoine.ID).RunAndReturn(func(_ context.Context, _ string) error {
		steps = append(steps, "revoke")
		return nil
	})
	f.events.EXPECT().Disconnect(antoine.ID).Run(func(string) { steps = append(steps, "disconnect") })
	// Two pages: a sub-agent comes before its session, which deletes it with itself.
	f.sessions.EXPECT().List(mock.Anything, antoine.ID, mock.MatchedBy(func(r *hubloov1.ListSessionsRequest) bool {
		return r.GetIncludeArchived() && r.GetPageToken() == ""
	})).Return(&hubloov1.ListSessionsResponse{
		Sessions:      []*hubloov1.Session{{Id: "ses_sub", ParentSessionId: "ses_a"}, {Id: "ses_b"}},
		NextPageToken: "next",
	}, nil).Once()
	f.sessions.EXPECT().List(mock.Anything, antoine.ID, mock.MatchedBy(func(r *hubloov1.ListSessionsRequest) bool {
		return r.GetPageToken() == "next"
	})).Return(&hubloov1.ListSessionsResponse{Sessions: []*hubloov1.Session{{Id: "ses_a", Archived: true}}}, nil).Once()
	// A session started by a request checked before the keys went.
	f.sessions.EXPECT().List(mock.Anything, antoine.ID, mock.Anything).
		Return(&hubloov1.ListSessionsResponse{Sessions: []*hubloov1.Session{{Id: "ses_late"}}}, nil).Once()
	for _, id := range []string{"ses_b", "ses_a", "ses_late"} {
		f.sessions.EXPECT().Delete(mock.Anything, antoine.ID, mock.MatchedBy(func(r *hubloov1.DeleteSessionRequest) bool {
			return r.GetSessionId() == id
		})).RunAndReturn(func(_ context.Context, _ string, _ *hubloov1.DeleteSessionRequest) error {
			steps = append(steps, "delete "+id)
			return nil
		})
	}
	f.keys.EXPECT().DeleteAll(mock.Anything, antoine.ID).RunAndReturn(func(_ context.Context, _ string) error {
		steps = append(steps, "delete the keys")
		return nil
	})

	require.NoError(t, f.admin.RemoveUser(t.Context(), antoine.ID))

	assert.Equal(t, []string{
		"cancel the codes", "revoke", "disconnect", "delete ses_b", "delete ses_a", "delete the keys", "delete ses_late",
	}, steps)
	_, err := f.users.Get(t.Context(), antoine.ID)
	require.ErrorIs(t, err, user.ErrNotFound)
	assert.Contains(t, f.logs.String(), `"sessions":3`)
}

func TestRemoveUserSkipsASessionDeletedMeanwhile(t *testing.T) {
	f := newFixture(t)
	antoine := f.antoine(t)
	f.pairings.EXPECT().CancelUser(mock.Anything, antoine.ID).Return(nil)
	f.keys.EXPECT().RevokeAll(mock.Anything, antoine.ID).Return(nil)
	f.events.EXPECT().Disconnect(antoine.ID)
	f.sessions.EXPECT().List(mock.Anything, antoine.ID, mock.Anything).
		Return(&hubloov1.ListSessionsResponse{Sessions: []*hubloov1.Session{{Id: "ses_a"}}}, nil)
	f.sessions.EXPECT().Delete(mock.Anything, antoine.ID, mock.Anything).Return(session.ErrNotFound)
	f.keys.EXPECT().DeleteAll(mock.Anything, antoine.ID).Return(nil)

	require.NoError(t, f.admin.RemoveUser(t.Context(), antoine.ID))
}

func TestRemoveUserNeverRemovesTheDefaultUserNorAnUnknownOne(t *testing.T) {
	f := newFixture(t)
	def, err := f.users.EnsureDefault(t.Context())
	require.NoError(t, err)

	require.ErrorIs(t, f.admin.RemoveUser(t.Context(), def.ID), user.ErrDefaultUser)
	require.ErrorIs(t, f.admin.RemoveUser(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz"), user.ErrNotFound)
}

func TestRemoveUserStopsAtTheFirstFailure(t *testing.T) {
	disk := errors.New("disk")
	for _, failing := range []string{"default", "codes", "revoke", "list", "delete", "keys", "late", "remove"} {
		t.Run(failing, func(t *testing.T) {
			f := newFixture(t)
			antoine := f.antoine(t)
			users := f.users
			fail := func(step string) error {
				if step == failing {
					return disk
				}
				return nil
			}
			if failing == "default" || failing == "remove" {
				mocked := usermocks.NewUserRepository(t)
				def := &user.User{ID: "usr_default"}
				mocked.EXPECT().EnsureDefault(mock.Anything).RunAndReturn(func(context.Context) (*user.User, error) {
					return def, fail("default")
				})
				mocked.EXPECT().Get(mock.Anything, antoine.ID).Return(antoine, nil).Maybe()
				mocked.EXPECT().Remove(mock.Anything, antoine.ID).Return(disk).Maybe()
				users = mocked
			}
			f.pairings.EXPECT().CancelUser(mock.Anything, antoine.ID).Return(fail("codes")).Maybe()
			f.keys.EXPECT().RevokeAll(mock.Anything, antoine.ID).Return(fail("revoke")).Maybe()
			f.events.EXPECT().Disconnect(antoine.ID).Maybe()
			listings := 0
			f.sessions.EXPECT().List(mock.Anything, antoine.ID, mock.Anything).RunAndReturn(
				func(context.Context, string, *hubloov1.ListSessionsRequest) (*hubloov1.ListSessionsResponse, error) {
					listings++
					if err := fail(map[int]string{1: "list", 2: "late"}[listings]); err != nil {
						return nil, err
					}
					return &hubloov1.ListSessionsResponse{Sessions: []*hubloov1.Session{{Id: "ses_a"}}}, nil
				}).Maybe()
			f.sessions.EXPECT().Delete(mock.Anything, antoine.ID, mock.Anything).Return(fail("delete")).Maybe()
			f.keys.EXPECT().DeleteAll(mock.Anything, antoine.ID).Return(fail("keys")).Maybe()

			err := admin.NewAdmin(f.pairings, users, f.keys, f.sessions, f.events, zerolog.Nop()).RemoveUser(t.Context(), antoine.ID)

			require.ErrorIs(t, err, disk)
		})
	}
}

func TestModuleProvidesTheAdmin(t *testing.T) {
	var a admin.Admin
	fxtest.New(t,
		fx.Supply(zerolog.Nop()),
		fx.Supply(fx.Annotate(pairingmocks.NewPairing(t), fx.As(new(pairing.Pairing)))),
		fx.Supply(fx.Annotate(usermocks.NewUserRepository(t), fx.As(new(user.UserRepository)))),
		fx.Supply(fx.Annotate(usermocks.NewKeyRepository(t), fx.As(new(user.KeyRepository)))),
		fx.Supply(fx.Annotate(sessionmocks.NewSessionService(t), fx.As(new(sessionservice.SessionService)))),
		fx.Supply(fx.Annotate(streammocks.NewStream(t), fx.As(new(stream.Stream)))),
		admin.Module, fx.Populate(&a)).RequireStart().RequireStop()

	assert.NotNil(t, a)
}
