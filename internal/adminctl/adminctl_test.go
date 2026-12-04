package adminctl_test

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/adminctl"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// fakeClient answers the code it made with the states of states, one per read, the last one
// again; it records what it was asked.
type fakeClient struct {
	mu        sync.Mutex
	createErr error
	states    []hubloov1.PairingState
	reads     int
	readErr   error
	cancelErr error
	cancelled []string
	users     []*hubloov1.AdminUser
	listErr   error
	removeErr error
	removed   []string
	// onRead runs at each read, as the service would meanwhile.
	onRead func()
	// nobody makes the code name nobody, as one whose key the service refused.
	nobody bool
	// created are the codes asked for.
	created []*hubloov1.CreatePairingRequest
}

const codeText = "hubloo1:ChpodHRwczovLzEwMC45Ni4xNDAuNDE6NzQ0MxAB"

func (f *fakeClient) CreatePairing(_ context.Context, req *hubloov1.CreatePairingRequest) (*hubloov1.CreatePairingResponse, error) {
	f.mu.Lock()
	f.created = append(f.created, req)
	f.mu.Unlock()
	if f.createErr != nil {
		return nil, f.createErr
	}
	return &hubloov1.CreatePairingResponse{Code: codeText, Pairing: &hubloov1.Pairing{
		CodeId: "pcd_01", State: hubloov1.PairingState_PAIRING_STATE_PENDING,
		ExpireTime: timestamppb.New(time.Now().Add(10 * time.Minute)),
		User:       &hubloov1.User{Name: req.GetNewUserName() + req.GetExistingUserName()},
	}}, nil
}

func (f *fakeClient) GetPairing(_ context.Context, codeID string) (*hubloov1.Pairing, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.onRead != nil {
		f.onRead()
	}
	if f.readErr != nil {
		return nil, f.readErr
	}
	state := f.states[min(f.reads, len(f.states)-1)]
	f.reads++
	got := &hubloov1.Pairing{CodeId: codeID, State: state, User: &hubloov1.User{Id: "usr_02", Name: "antoine"}}
	if f.nobody {
		got.User.Id = ""
	}
	return got, nil
}

func (f *fakeClient) CancelPairing(_ context.Context, codeID string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.cancelled = append(f.cancelled, codeID)
	return f.cancelErr
}

func (f *fakeClient) ListUsers(context.Context) ([]*hubloov1.AdminUser, error) {
	return f.users, f.listErr
}

func (f *fakeClient) RemoveUser(_ context.Context, userID string) error {
	f.removed = append(f.removed, userID)
	return f.removeErr
}

func (f *fakeClient) Address() string { return "unix:/tmp/h.sock" }

var newAntoine = &hubloov1.CreatePairingRequest{Target: &hubloov1.CreatePairingRequest_NewUserName{NewUserName: "antoine"}}

func TestPairShowsTheCodeAndWaitsUntilItIsUsed(t *testing.T) {
	client := &fakeClient{states: []hubloov1.PairingState{
		hubloov1.PairingState_PAIRING_STATE_PENDING, hubloov1.PairingState_PAIRING_STATE_USED,
	}}
	var out bytes.Buffer

	err := adminctl.Pair(t.Context(), client, newAntoine, &out, time.Millisecond)

	require.NoError(t, err)
	text := out.String()
	assert.Contains(t, text, "trust each other")
	assert.Contains(t, text, "a new person named antoine")
	assert.Contains(t, text, codeText)
	assert.Contains(t, text, "█")
	assert.Contains(t, text, "Paired: antoine (usr_02).")
	assert.Equal(t, 2, client.reads)
	assert.Empty(t, client.cancelled)
}

func TestPairFailsWhenTheServiceRefusedTheKeyOfItsCode(t *testing.T) {
	client := &fakeClient{states: []hubloov1.PairingState{hubloov1.PairingState_PAIRING_STATE_USED}, nobody: true}

	err := adminctl.Pair(t.Context(), client, newAntoine, &bytes.Buffer{}, time.Millisecond)

	require.ErrorIs(t, err, adminctl.ErrNotPaired)
	require.ErrorContains(t, err, "refused the key")
}

func TestPairForAnExistingPersonSaysSo(t *testing.T) {
	client := &fakeClient{states: []hubloov1.PairingState{hubloov1.PairingState_PAIRING_STATE_USED}}
	var out bytes.Buffer
	req := &hubloov1.CreatePairingRequest{Target: &hubloov1.CreatePairingRequest_ExistingUserName{ExistingUserName: "default"}}

	require.NoError(t, adminctl.Pair(t.Context(), client, req, &out, time.Millisecond))

	assert.Contains(t, out.String(), "a new key for default")
}

func TestPairForAPersonTheAppNamesSaysSoThenTheNameTheyGot(t *testing.T) {
	client := &fakeClient{states: []hubloov1.PairingState{
		hubloov1.PairingState_PAIRING_STATE_PENDING, hubloov1.PairingState_PAIRING_STATE_USED,
	}}
	var out bytes.Buffer

	require.NoError(t, adminctl.Pair(t.Context(), client, &hubloov1.CreatePairingRequest{}, &out, time.Millisecond))

	text := out.String()
	assert.Contains(t, text, "trust each other")
	assert.Contains(t, text, "Pairing code for a new person, named by their app, valid once until")
	assert.Contains(t, text, "Paired: antoine (usr_02).")
}

func TestPairFailsWhenTheCodeEndsUnused(t *testing.T) {
	for state, why := range map[hubloov1.PairingState]string{
		hubloov1.PairingState_PAIRING_STATE_EXPIRED:     "expired",
		hubloov1.PairingState_PAIRING_STATE_CANCELLED:   "cancelled",
		hubloov1.PairingState_PAIRING_STATE_BURNT:       "burnt",
		hubloov1.PairingState_PAIRING_STATE_UNSPECIFIED: "does not know",
	} {
		client := &fakeClient{states: []hubloov1.PairingState{state}}

		err := adminctl.Pair(t.Context(), client, newAntoine, &bytes.Buffer{}, time.Millisecond)

		require.ErrorIs(t, err, adminctl.ErrNotPaired, state)
		require.ErrorContains(t, err, why, state)
	}
}

func TestPairCancelsTheCodeWhenInterrupted(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	client := &fakeClient{states: []hubloov1.PairingState{hubloov1.PairingState_PAIRING_STATE_PENDING}, onRead: cancel}

	err := adminctl.Pair(ctx, client, newAntoine, &bytes.Buffer{}, time.Millisecond)

	require.ErrorIs(t, err, adminctl.ErrNotPaired)
	require.ErrorContains(t, err, "cancelled")
	assert.Equal(t, []string{"pcd_01"}, client.cancelled)
}

func TestPairCancelsTheCodeWhenInterruptedBetweenReads(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	client := &fakeClient{states: []hubloov1.PairingState{hubloov1.PairingState_PAIRING_STATE_PENDING}}

	err := adminctl.Pair(ctx, client, newAntoine, &bytes.Buffer{}, time.Hour)

	require.ErrorIs(t, err, adminctl.ErrNotPaired)
	assert.Equal(t, []string{"pcd_01"}, client.cancelled)
}

func TestPairTellsHowACodeEndedWhenInterruptedTooLate(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	client := &fakeClient{
		states:    []hubloov1.PairingState{hubloov1.PairingState_PAIRING_STATE_USED},
		cancelErr: &adminctl.APIError{Status: 409, Code: "PAIRING_NOT_PENDING", Message: "the code is no longer pending"},
	}
	var out bytes.Buffer

	require.NoError(t, adminctl.Pair(ctx, client, newAntoine, &out, time.Hour))

	assert.Contains(t, out.String(), "Paired: antoine")
}

func TestPairFailsWhenTheServiceFails(t *testing.T) {
	refused := &adminctl.APIError{Status: 409, Code: "PUBLIC_URL_MISSING", Message: "HUBLOO_PUBLIC_URL is not set"}
	err := adminctl.Pair(t.Context(), &fakeClient{createErr: refused}, newAntoine, &bytes.Buffer{}, time.Millisecond)
	require.ErrorIs(t, err, refused)
	require.ErrorContains(t, err, "HUBLOO_PUBLIC_URL is not set (PUBLIC_URL_MISSING)")

	disk := errors.New("disk")
	err = adminctl.Pair(t.Context(), &fakeClient{readErr: disk}, newAntoine, &bytes.Buffer{}, time.Millisecond)
	require.ErrorIs(t, err, disk)

	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	err = adminctl.Pair(ctx, &fakeClient{cancelErr: disk}, newAntoine, &bytes.Buffer{}, time.Hour)
	require.ErrorIs(t, err, disk)

	late := &adminctl.APIError{Code: "PAIRING_NOT_PENDING"}
	err = adminctl.Pair(ctx, &fakeClient{cancelErr: late, readErr: disk}, newAntoine, &bytes.Buffer{}, time.Hour)
	require.ErrorIs(t, err, disk)

	err = adminctl.Pair(t.Context(), &fakeClient{states: []hubloov1.PairingState{hubloov1.PairingState_PAIRING_STATE_USED}},
		newAntoine, failingWriter{}, time.Millisecond)
	require.ErrorContains(t, err, "write the code")
}

// failingWriter fails every write, as a closed terminal.
type failingWriter struct{}

func (failingWriter) Write([]byte) (int, error) { return 0, errors.New("closed") }

func TestTheQRCodeIsDrawnTwoRowsPerLine(t *testing.T) {
	client := &fakeClient{states: []hubloov1.PairingState{hubloov1.PairingState_PAIRING_STATE_USED}}
	var out bytes.Buffer

	require.NoError(t, adminctl.Pair(t.Context(), client, newAntoine, &out, time.Millisecond))

	var rows []string
	for line := range strings.SplitSeq(out.String(), "\n") {
		if strings.HasPrefix(line, "\x1b[97;40m") {
			rows = append(rows, strings.TrimSuffix(strings.TrimPrefix(line, "\x1b[97;40m"), "\x1b[0m"))
		}
	}
	require.NotEmpty(t, rows)
	width := len([]rune(rows[0]))
	assert.Len(t, rows, (width+1)/2, "square: two rows of modules per line")
	assert.Equal(t, strings.Repeat("█", width), rows[0], "the quiet zone on top, white")
	assert.True(t, strings.HasPrefix(rows[1], "██"), "and on the left")
}

var people = []*hubloov1.AdminUser{
	{User: &hubloov1.User{Id: "usr_01", Name: "default"}},
	{User: &hubloov1.User{Id: "usr_02", Name: "antoine"}, Keys: []*hubloov1.UserKey{
		{
			KeyId: "J1bnLX68Z1GC8bRf8XBciVBThqeBzZn_IzPwnV9bRBE", CreateTime: timestamppb.New(time.Date(2026, 12, 3, 13, 58, 0, 0, time.Local)),
			LastUsedTime: timestamppb.New(time.Date(2026, 12, 3, 14, 2, 0, 0, time.Local)),
		},
		{KeyId: "BrzzWqWQhL1oBCYiQ5bXl5-xF0pNCdHuXv__Huo1AGU", CreateTime: timestamppb.New(time.Date(2026, 12, 3, 14, 30, 0, 0, time.Local))},
	}},
}

func TestListUsersWritesALinePerKey(t *testing.T) {
	var out bytes.Buffer

	require.NoError(t, adminctl.ListUsers(t.Context(), &fakeClient{users: people}, &out))

	assert.Equal(t, strings.Join([]string{
		"NAME     KEY                                          ADDED             LAST REQUEST",
		"default  -                                                              ",
		"antoine  J1bnLX68Z1GC8bRf8XBciVBThqeBzZn_IzPwnV9bRBE  2026-12-03 13:58  2026-12-03 14:02",
		"         BrzzWqWQhL1oBCYiQ5bXl5-xF0pNCdHuXv__Huo1AGU  2026-12-03 14:30  never",
		"",
	}, "\n"), out.String())
}

func TestListUsersFailsWhenTheServiceFails(t *testing.T) {
	disk := errors.New("disk")
	require.ErrorIs(t, adminctl.ListUsers(t.Context(), &fakeClient{listErr: disk}, &bytes.Buffer{}), disk)
	require.Error(t, adminctl.ListUsers(t.Context(), &fakeClient{users: people}, failingWriter{}))
}

func TestRemoveUserRemovesThePersonOfTheName(t *testing.T) {
	client := &fakeClient{users: people}
	var out bytes.Buffer

	require.NoError(t, adminctl.RemoveUser(t.Context(), client, "antoine", &out))

	assert.Equal(t, []string{"usr_02"}, client.removed)
	assert.Contains(t, out.String(), "Removed antoine")
}

func TestRemoveUserFailsForNobodyOrWhenTheServiceRefuses(t *testing.T) {
	err := adminctl.RemoveUser(t.Context(), &fakeClient{users: people}, "leo", &bytes.Buffer{})
	require.ErrorIs(t, err, adminctl.ErrNoSuchPerson)

	refused := &adminctl.APIError{Status: 409, Code: "DEFAULT_USER", Message: "the default user cannot be removed"}
	err = adminctl.RemoveUser(t.Context(), &fakeClient{users: people, removeErr: refused}, "default", &bytes.Buffer{})
	require.ErrorIs(t, err, refused)

	disk := errors.New("disk")
	require.ErrorIs(t, adminctl.RemoveUser(t.Context(), &fakeClient{listErr: disk}, "antoine", &bytes.Buffer{}), disk)
	require.Error(t, adminctl.RemoveUser(t.Context(), &fakeClient{users: people}, "antoine", failingWriter{}))
}
