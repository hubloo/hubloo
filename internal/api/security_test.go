package api_test

import (
	"context"
	"encoding/base64"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/api"
	cardmocks "github.com/hubloo/hubloo/internal/card/mocks"
	directorymocks "github.com/hubloo/hubloo/internal/directory/mocks"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/identity/signed"
	"github.com/hubloo/hubloo/internal/identity/signed/signedtest"
	importermocks "github.com/hubloo/hubloo/internal/importer/mocks"
	inspectormocks "github.com/hubloo/hubloo/internal/inspector/mocks"
	"github.com/hubloo/hubloo/internal/machine/mocks"
	modulemocks "github.com/hubloo/hubloo/internal/module/mocks"
	pairingmocks "github.com/hubloo/hubloo/internal/pairing/mocks"
	projectmocks "github.com/hubloo/hubloo/internal/project/mocks"
	searchmocks "github.com/hubloo/hubloo/internal/search/mocks"
	sessionmocks "github.com/hubloo/hubloo/internal/sessionservice/mocks"
	streammocks "github.com/hubloo/hubloo/internal/stream/mocks"
	runmocks "github.com/hubloo/hubloo/internal/taskrunservice/mocks"
	taskmocks "github.com/hubloo/hubloo/internal/taskservice/mocks"
	toolmocks "github.com/hubloo/hubloo/internal/tool/mocks"
	"github.com/hubloo/hubloo/internal/user"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
)

// signedNetwork is the handler of the network with the signed identity of the service, which
// knows the key of registered alone, over routes whose mocks expect nothing: a request that reaches
// any route fails the test.
func signedNetwork(t *testing.T, pending bool, registered *signedtest.Signer) http.Handler {
	t.Helper()
	machines := mocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(studio, nil).Maybe()
	keys := usermocks.NewKeyRepository(t)
	keys.EXPECT().Find(mock.Anything, mock.Anything).RunAndReturn(func(_ context.Context, keyID string) (*user.Key, error) {
		if keyID != registered.KeyID(t) {
			return nil, user.ErrKeyNotFound
		}
		return &user.Key{ID: keyID, UserID: person, PublicKey: registered.PublicKey(t)}, nil
	}).Maybe()
	keys.EXPECT().Touch(mock.Anything, mock.Anything, mock.Anything).Return(nil).Maybe()
	lc := fxtest.NewLifecycle(t)
	network := signed.New(lc, keys, machines, zerolog.Nop())
	lc.RequireStart()
	t.Cleanup(lc.RequireStop)
	pairings := pairingmocks.NewPairing(t)
	pairings.EXPECT().Pending().Return(pending).Maybe()
	routes := api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t),
		identity.Resolved(), projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t),
		sessionmocks.NewSessionService(t), modulemocks.NewRunner(t), inspectormocks.NewInspector(t),
		importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
	return api.NewNetworkHandler(network, pairings, generations(t), routes, zerolog.Nop())
}

// forge signs r with signer, then replaces the signature with another of the same size.
func forge(t *testing.T, signer *signedtest.Signer, r *http.Request) {
	t.Helper()
	signer.Sign(t, r)
	r.Header.Set("Signature", "hubloo=:"+base64.StdEncoding.EncodeToString(make([]byte, 64))+":")
}

// Every route the API declares, and a few it does not, refuses on the network a request without a
// valid signature of a registered key, before any route reads it, with or without a code pending.
func TestTheSignedNetworkRefusesEveryRouteToARequestNotValidlySigned(t *testing.T) {
	registered := signedtest.NewSigner(t, studio.GetId())
	stranger := signedtest.NewSigner(t, studio.GetId())
	elsewhere := &signedtest.Signer{Key: registered.Key, MachineID: "mch_02"}
	ways := map[string]func(t *testing.T, r *http.Request){
		"unsigned":                 func(*testing.T, *http.Request) {},
		"badly signed":             func(t *testing.T, r *http.Request) { forge(t, registered, r) },
		"signed by an unknown key": func(t *testing.T, r *http.Request) { stranger.Sign(t, r) },
		"signed for another machine": func(t *testing.T, r *http.Request) {
			elsewhere.Sign(t, r)
		},
	}
	extra := []api.Route{
		{Method: http.MethodGet, Path: "/v1/health"},
		{Method: http.MethodGet, Path: "/v1/sessions/{session_id}/assets/{asset_id}"},
		{Method: http.MethodGet, Path: "/v1/nothing"},
		{Method: http.MethodGet, Path: "/v1/admin/nothing"},
	}
	for _, pending := range []bool{false, true} {
		for _, route := range append(api.Routes(), extra...) {
			if pending && api.NetworkOnly(route) {
				continue
			}
			for how, sign := range ways {
				r := routeRequest(t, route, "")
				sign(t, r)
				rec := httptest.NewRecorder()

				signedNetwork(t, pending, registered).ServeHTTP(rec, r)

				requireUnauthenticated(t, rec, fmt.Sprintf("%s %s %s, pending %v", how, route.Method, route.Path, pending))
			}
		}
	}
}

// The administration does not exist on the network, even to a request validly signed.
func TestTheSignedNetworkServesNoRouteOfTheSocket(t *testing.T) {
	registered := signedtest.NewSigner(t, studio.GetId())
	for _, route := range append(api.Routes(), api.Route{Method: http.MethodGet, Path: "/v1/nothing"}) {
		if !api.SocketOnly(route) && route.Path != "/v1/nothing" {
			continue
		}
		r := routeRequest(t, route, "")
		registered.Sign(t, r)
		rec := httptest.NewRecorder()

		signedNetwork(t, false, registered).ServeHTTP(rec, r)

		assert.Equal(t, http.StatusNotFound, rec.Code, route)
		assert.Equal(t, "NOT_FOUND", errorCode(t, rec), route)
	}
}
