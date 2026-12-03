package api_test

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	adminmocks "github.com/hubloo/hubloo/internal/admin/mocks"
	"github.com/hubloo/hubloo/internal/api"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/pairing"
	pairingmocks "github.com/hubloo/hubloo/internal/pairing/mocks"
	"github.com/hubloo/hubloo/internal/user"
)

// adminRequest sends a request to a route of the administration on the socket, in JSON.
func adminRequest(t *testing.T, pairings *pairingmocks.Pairing, people *adminmocks.Admin, method, path, body string) *httptest.ResponseRecorder {
	t.Helper()
	handler := api.NewSocketHandler(http.NotFoundHandler(), pairings, people, zerolog.Nop())
	r := httptest.NewRequestWithContext(t.Context(), method, path, bytes.NewReader([]byte(body)))
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, r)
	return rec
}

func TestCreatePairingAnswersTheCode(t *testing.T) {
	pairings := pairingmocks.NewPairing(t)
	created := &hubloov1.CreatePairingResponse{Code: "hubloo1:x", Pairing: &hubloov1.Pairing{CodeId: "pcd_01"}}
	pairings.EXPECT().Create(mock.Anything, mock.MatchedBy(func(r *hubloov1.CreatePairingRequest) bool {
		return r.GetNewUserName() == "antoine"
	})).Return(created, nil)

	rec := adminRequest(t, pairings, adminmocks.NewAdmin(t), http.MethodPost, "/v1/admin/pairings", `{"new_user_name":"antoine"}`)

	require.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.CreatePairingResponse
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
	assert.True(t, proto.Equal(created, &got))
}

func TestCreatePairingAnswersItsFailures(t *testing.T) {
	for _, tc := range []struct {
		err    error
		status int
		code   string
	}{
		{err: pairing.ErrNetworkOff, status: http.StatusConflict, code: "NETWORK_OFF"},
		{err: pairing.ErrNoPublicURL, status: http.StatusConflict, code: "PUBLIC_URL_MISSING"},
		{err: fmt.Errorf("%w: a name has 1 to 32 characters", pairing.ErrInvalidArgument), status: http.StatusBadRequest, code: "INVALID_ARGUMENT"},
		{err: user.ErrNameTaken, status: http.StatusConflict, code: "USER_NAME_TAKEN"},
		{err: fmt.Errorf("find: %w", user.ErrNotFound), status: http.StatusNotFound, code: "USER_NOT_FOUND"},
		{err: pairing.ErrTooMany, status: http.StatusTooManyRequests, code: "TOO_MANY_PAIRINGS"},
		{err: errors.New("disk"), status: http.StatusInternalServerError, code: "INTERNAL"},
	} {
		pairings := pairingmocks.NewPairing(t)
		pairings.EXPECT().Create(mock.Anything, mock.Anything).Return(nil, tc.err)

		rec := adminRequest(t, pairings, adminmocks.NewAdmin(t), http.MethodPost, "/v1/admin/pairings", `{"new_user_name":"x"}`)

		assert.Equal(t, tc.status, rec.Code, tc.err)
		assert.Equal(t, tc.code, errorCode(t, rec), tc.err)
	}
}

func TestCreatePairingRefusesABodyThatIsNotARequest(t *testing.T) {
	rec := adminRequest(t, pairingmocks.NewPairing(t), adminmocks.NewAdmin(t), http.MethodPost, "/v1/admin/pairings", `{"nope":1}`)

	assert.Equal(t, http.StatusBadRequest, rec.Code)
	assert.Equal(t, "INVALID_ARGUMENT", errorCode(t, rec))
	assert.Contains(t, rec.Body.String(), "not a CreatePairingRequest")
}

func TestGetAndCancelAPairing(t *testing.T) {
	pairings := pairingmocks.NewPairing(t)
	pending := &hubloov1.Pairing{CodeId: "pcd_01", State: hubloov1.PairingState_PAIRING_STATE_PENDING}
	pairings.EXPECT().Get(mock.Anything, "pcd_01").Return(pending, nil)
	pairings.EXPECT().Cancel(mock.Anything, "pcd_01").Return(nil)

	got := adminRequest(t, pairings, adminmocks.NewAdmin(t), http.MethodGet, "/v1/admin/pairings/pcd_01", "")
	cancelled := adminRequest(t, pairings, adminmocks.NewAdmin(t), http.MethodDelete, "/v1/admin/pairings/pcd_01", "")

	require.Equal(t, http.StatusOK, got.Code)
	var read hubloov1.GetPairingResponse
	require.NoError(t, protojson.Unmarshal(got.Body.Bytes(), &read))
	assert.True(t, proto.Equal(pending, read.GetPairing()))
	assert.Equal(t, http.StatusOK, cancelled.Code)
}

func TestGetAndCancelAnswerAnUnknownOrFinishedCode(t *testing.T) {
	pairings := pairingmocks.NewPairing(t)
	pairings.EXPECT().Get(mock.Anything, "pcd_01").Return(nil, pairing.ErrNotFound)
	pairings.EXPECT().Cancel(mock.Anything, "pcd_01").Return(pairing.ErrNotFound)
	pairings.EXPECT().Cancel(mock.Anything, "pcd_02").Return(pairing.ErrNotPending)

	for path, want := range map[string]int{
		http.MethodGet + " /v1/admin/pairings/pcd_01":    http.StatusNotFound,
		http.MethodDelete + " /v1/admin/pairings/pcd_01": http.StatusNotFound,
		http.MethodDelete + " /v1/admin/pairings/pcd_02": http.StatusConflict,
	} {
		var method, target string
		_, err := fmt.Sscan(path, &method, &target)
		require.NoError(t, err)

		rec := adminRequest(t, pairings, adminmocks.NewAdmin(t), method, target, "")

		assert.Equal(t, want, rec.Code, path)
	}
}

func TestListUsersAnswersThePeople(t *testing.T) {
	people := adminmocks.NewAdmin(t)
	listed := []*hubloov1.AdminUser{{User: &hubloov1.User{Id: "usr_01", Name: "default"}}}
	people.EXPECT().ListUsers(mock.Anything).Return(listed, nil)

	rec := adminRequest(t, pairingmocks.NewPairing(t), people, http.MethodGet, "/v1/admin/users", "")

	require.Equal(t, http.StatusOK, rec.Code)
	var got hubloov1.ListUsersResponse
	require.NoError(t, protojson.Unmarshal(rec.Body.Bytes(), &got))
	assert.True(t, proto.Equal(&hubloov1.ListUsersResponse{Users: listed}, &got))
}

func TestRemoveUserGoesOnWhenTheCommandLeaves(t *testing.T) {
	people := adminmocks.NewAdmin(t)
	people.EXPECT().RemoveUser(mock.Anything, "usr_02").RunAndReturn(func(ctx context.Context, _ string) error {
		return ctx.Err()
	})
	handler := api.NewSocketHandler(http.NotFoundHandler(), pairingmocks.NewPairing(t), people, zerolog.Nop())
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	rec := httptest.NewRecorder()

	handler.ServeHTTP(rec, httptest.NewRequestWithContext(ctx, http.MethodDelete, "/v1/admin/users/usr_02", nil))

	assert.Equal(t, http.StatusOK, rec.Code)
}

func TestRemoveUserAnswersItsFailures(t *testing.T) {
	for _, tc := range []struct {
		err    error
		status int
		code   string
	}{
		{err: user.ErrNotFound, status: http.StatusNotFound, code: "USER_NOT_FOUND"},
		{err: user.ErrDefaultUser, status: http.StatusConflict, code: "DEFAULT_USER"},
		{err: errors.New("disk"), status: http.StatusInternalServerError, code: "INTERNAL"},
	} {
		people := adminmocks.NewAdmin(t)
		people.EXPECT().RemoveUser(mock.Anything, "usr_02").Return(tc.err)

		rec := adminRequest(t, pairingmocks.NewPairing(t), people, http.MethodDelete, "/v1/admin/users/usr_02", "")

		assert.Equal(t, tc.status, rec.Code, tc.err)
		assert.Equal(t, tc.code, errorCode(t, rec), tc.err)
	}
}

// The routes of the administration refuse a request the socket did not mark local, whatever the
// handler that serves them: they fail closed.
func TestTheAdministrationRefusesARequestNotMarkedLocal(t *testing.T) {
	handler := api.AdminRoutes(pairingmocks.NewPairing(t), adminmocks.NewAdmin(t), zerolog.Nop())
	for _, route := range api.Routes() {
		if !api.SocketOnly(route) {
			continue
		}
		r := httptest.NewRequestWithContext(identity.WithUser(t.Context(), "usr_01"), route.Method,
			strings.ReplaceAll(strings.ReplaceAll(route.Path, "{code_id}", "pcd_01"), "{user_id}", "usr_02"), nil)
		rec := httptest.NewRecorder()

		handler.ServeHTTP(rec, r)

		assert.Equal(t, http.StatusForbidden, rec.Code, route)
		assert.Equal(t, "PERMISSION_DENIED", errorCode(t, rec), route)
	}
}
