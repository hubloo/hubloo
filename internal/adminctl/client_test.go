package adminctl_test

import (
	"bytes"
	"context"
	"errors"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/spf13/cobra"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	adminmocks "github.com/hubloo/hubloo/internal/admin/mocks"
	"github.com/hubloo/hubloo/internal/adminctl"
	"github.com/hubloo/hubloo/internal/api"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/pairing"
	pairingmocks "github.com/hubloo/hubloo/internal/pairing/mocks"
	"github.com/hubloo/hubloo/internal/user"
)

// socketDir returns a directory whose paths stay under the length limit of a Unix socket.
func socketDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "hub")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

// serveSocket serves handler on a Unix socket until the end of the test and returns its path.
func serveSocket(t *testing.T, handler http.Handler) string {
	t.Helper()
	path := filepath.Join(socketDir(t), "h.sock")
	ln, err := (&net.ListenConfig{}).Listen(t.Context(), "unix", path)
	require.NoError(t, err)
	srv := &http.Server{Handler: handler, ReadHeaderTimeout: 5 * time.Second}
	go func() { _ = srv.Serve(ln) }()
	t.Cleanup(func() { _ = srv.Close() })
	return path
}

// The client and the routes of the socket agree, each through the real other.
func TestTheSocketClientSpeaksToTheRoutesOfTheSocket(t *testing.T) {
	pairings := pairingmocks.NewPairing(t)
	people := adminmocks.NewAdmin(t)
	created := &hubloov1.CreatePairingResponse{Code: "hubloo1:x", Pairing: &hubloov1.Pairing{CodeId: "pcd_01"}}
	pairings.EXPECT().Create(mock.Anything, mock.MatchedBy(func(r *hubloov1.CreatePairingRequest) bool {
		return r.GetExistingUserName() == "default"
	})).Return(created, nil)
	pending := &hubloov1.Pairing{CodeId: "pcd_01", State: hubloov1.PairingState_PAIRING_STATE_PENDING}
	pairings.EXPECT().Get(mock.Anything, "pcd_01").Return(pending, nil)
	pairings.EXPECT().Cancel(mock.Anything, "pcd_01").Return(nil)
	listed := []*hubloov1.AdminUser{{User: &hubloov1.User{Id: "usr_01", Name: "default"}}}
	people.EXPECT().ListUsers(mock.Anything).Return(listed, nil)
	people.EXPECT().RemoveUser(mock.Anything, "usr_02").Return(nil)
	path := serveSocket(t, api.NewSocketHandler(http.NotFoundHandler(), pairings, people, zerolog.Nop()))
	client := adminctl.NewSocketClient(path)
	ctx := t.Context()

	gotCreated, err := client.CreatePairing(ctx, &hubloov1.CreatePairingRequest{
		Target: &hubloov1.CreatePairingRequest_ExistingUserName{ExistingUserName: "default"},
	})
	require.NoError(t, err)
	gotPending, err := client.GetPairing(ctx, "pcd_01")
	require.NoError(t, err)
	require.NoError(t, client.CancelPairing(ctx, "pcd_01"))
	gotPeople, err := client.ListUsers(ctx)
	require.NoError(t, err)
	require.NoError(t, client.RemoveUser(ctx, "usr_02"))

	assert.True(t, proto.Equal(created, gotCreated))
	assert.True(t, proto.Equal(pending, gotPending))
	require.Len(t, gotPeople, 1)
	assert.True(t, proto.Equal(listed[0], gotPeople[0]))
	assert.Equal(t, "unix:"+path, client.Address())
}

func TestTheSocketClientReturnsTheEnvelopeOfAFailure(t *testing.T) {
	pairings := pairingmocks.NewPairing(t)
	people := adminmocks.NewAdmin(t)
	pairings.EXPECT().Create(mock.Anything, mock.Anything).Return(nil, pairing.ErrNoPublicURL)
	pairings.EXPECT().Get(mock.Anything, "pcd_01").Return(nil, pairing.ErrNotFound)
	pairings.EXPECT().Cancel(mock.Anything, "pcd_01").Return(pairing.ErrNotPending)
	people.EXPECT().ListUsers(mock.Anything).Return(nil, errors.New("disk"))
	people.EXPECT().RemoveUser(mock.Anything, "usr_01").Return(user.ErrDefaultUser)
	client := adminctl.NewSocketClient(serveSocket(t, api.NewSocketHandler(http.NotFoundHandler(), pairings, people, zerolog.Nop())))
	ctx := t.Context()
	code := func(err error) string {
		var apiErr *adminctl.APIError
		require.ErrorAs(t, err, &apiErr)
		return apiErr.Code
	}

	_, err := client.CreatePairing(ctx, &hubloov1.CreatePairingRequest{})
	assert.Equal(t, "PUBLIC_URL_MISSING", code(err))
	_, err = client.GetPairing(ctx, "pcd_01")
	assert.Equal(t, "PAIRING_NOT_FOUND", code(err))
	assert.Equal(t, "PAIRING_NOT_PENDING", code(client.CancelPairing(ctx, "pcd_01")))
	_, err = client.ListUsers(ctx)
	assert.Equal(t, "INTERNAL", code(err))
	assert.Equal(t, "DEFAULT_USER", code(client.RemoveUser(ctx, "usr_01")))
}

func TestTheSocketClientFailsOnAnAnswerItCannotRead(t *testing.T) {
	path := serveSocket(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			_, _ = w.Write([]byte{0xff, 0xff})
			return
		}
		http.Error(w, "plain text", http.StatusBadGateway)
	}))
	client := adminctl.NewSocketClient(path)

	_, err := client.ListUsers(t.Context())
	require.ErrorContains(t, err, "read the answer")
	err = client.RemoveUser(t.Context(), "usr_02")
	var apiErr *adminctl.APIError
	require.ErrorAs(t, err, &apiErr)
	assert.Equal(t, http.StatusBadGateway, apiErr.Status)
	assert.Equal(t, "UNKNOWN", apiErr.Code)
}

func TestTheSocketClientSaysWhenTheServiceDoesNotAnswer(t *testing.T) {
	client := adminctl.NewSocketClient(filepath.Join(socketDir(t), "none.sock"))
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()

	_, err := client.ListUsers(ctx)

	require.ErrorContains(t, err, "does not answer on unix:")
}

func TestTheCommandsReachTheSocketOfTheConfiguration(t *testing.T) {
	dir := socketDir(t)
	t.Setenv("HUBLOO_DATA_DIR", dir)
	var sockets []string
	client := &fakeClient{users: people, states: []hubloov1.PairingState{hubloov1.PairingState_PAIRING_STATE_USED}}
	newClient := func(socket string) adminctl.Client {
		sockets = append(sockets, socket)
		return client
	}
	run := func(args ...string) (string, error) {
		cmd := adminctl.UsersCommand(newClient)
		if args[0] == "pair" {
			cmd = adminctl.PairCommand(newClient)
		}
		var out bytes.Buffer
		cmd.SetOut(&out)
		cmd.SetErr(&out)
		cmd.SetArgs(args[1:])
		err := cmd.ExecuteContext(t.Context())
		return out.String(), err
	}

	listed, err := run("users")
	require.NoError(t, err)
	removed, err := run("users", "remove", "antoine")
	require.NoError(t, err)

	assert.Contains(t, listed, "antoine")
	assert.Contains(t, removed, "Removed antoine")
	assert.Equal(t, []string{filepath.Join(dir, "hubloo.sock"), filepath.Join(dir, "hubloo.sock")}, sockets)
	for _, args := range [][]string{{"pair", "antoine", "--user", "default"}, {"pair", "a", "b"}} {
		_, err := run(args...)
		require.ErrorContains(t, err, "name a new person", args)
	}
	for _, args := range [][]string{{"pair", "--user", ""}, {"pair", "--user="}} {
		_, err := run(args...)
		require.ErrorContains(t, err, "--user needs the name", args)
	}
}

func TestThePairCommandMakesTheCodeAskedFor(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", socketDir(t))
	client := &fakeClient{states: []hubloov1.PairingState{hubloov1.PairingState_PAIRING_STATE_USED}}
	for _, args := range [][]string{{"antoine"}, {"--user", "default"}, {}} {
		cmd := adminctl.PairCommand(func(string) adminctl.Client { return client })
		var out bytes.Buffer
		cmd.SetOut(&out)
		cmd.SetArgs(args)

		require.NoError(t, cmd.ExecuteContext(t.Context()), args)

		assert.Contains(t, out.String(), "Paired: antoine", args)
	}

	require.Len(t, client.created, 3)
	assert.Equal(t, "antoine", client.created[0].GetNewUserName())
	assert.Equal(t, "default", client.created[1].GetExistingUserName())
	assert.Nil(t, client.created[2].GetTarget(), "a person the app names")
}

func TestTheCommandsRefuseABadConfiguration(t *testing.T) {
	t.Setenv("HUBLOO_NETWORK", "tailscale")
	for _, cmd := range []*cobraCommand{
		{adminctl.PairCommand(nil), []string{"antoine"}},
		{adminctl.UsersCommand(nil), nil},
		{adminctl.UsersCommand(nil), []string{"remove", "antoine"}},
	} {
		cmd.SetArgs(cmd.args)
		cmd.SetOut(&bytes.Buffer{})
		cmd.SetErr(&bytes.Buffer{})

		require.Error(t, cmd.ExecuteContext(t.Context()))
	}
}

// cobraCommand is a command and the arguments it runs with.
type cobraCommand struct {
	*cobra.Command
	args []string
}
