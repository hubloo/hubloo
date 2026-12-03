package api

import (
	"context"
	"errors"
	"fmt"
	"net/http"

	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/admin"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/pairing"
	"github.com/hubloo/hubloo/internal/user"
)

// adminRoutes serve the routes of AdminService, on the socket alone: they act for the machine,
// whoever its default user is.
type adminRoutes struct {
	pairings pairing.Pairing
	people   admin.Admin
	enc      encoder
}

// adminFailures are the answers of the domain errors of the administration (docs/remote.md).
var adminFailures = []failure{
	{pairing.ErrNetworkOff, http.StatusConflict, "the network listener is off"},
	{pairing.ErrNoPublicURL, http.StatusConflict, "HUBLOO_PUBLIC_URL is not set"},
	{pairing.ErrInvalidArgument, http.StatusBadRequest, ""},
	{pairing.ErrTooMany, http.StatusTooManyRequests, "too many codes are pending"},
	{pairing.ErrNotFound, http.StatusNotFound, "the code does not exist"},
	{pairing.ErrNotPending, http.StatusConflict, "the code is no longer pending"},
	{user.ErrNameTaken, http.StatusConflict, "a person goes by that name already"},
	{user.ErrNotFound, http.StatusNotFound, "the person does not exist"},
	{user.ErrDefaultUser, http.StatusConflict, "the default user cannot be removed"},
}

// handler returns the handler of the routes, every other path under them answered NOT_FOUND, and
// every request not marked local refused.
func (a adminRoutes) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /v1/admin/pairings", a.serve(func(r *http.Request) (proto.Message, error) {
		req := &hubloov1.CreatePairingRequest{}
		if err := decode(r, req); err != nil {
			return nil, fmt.Errorf("%w: the body is not a CreatePairingRequest", pairing.ErrInvalidArgument)
		}
		return a.pairings.Create(r.Context(), req)
	}))
	mux.HandleFunc("GET /v1/admin/pairings/{code_id}", a.serve(func(r *http.Request) (proto.Message, error) {
		got, err := a.pairings.Get(r.Context(), r.PathValue("code_id"))
		return &hubloov1.GetPairingResponse{Pairing: got}, err
	}))
	mux.HandleFunc("DELETE /v1/admin/pairings/{code_id}", a.serve(func(r *http.Request) (proto.Message, error) {
		return &hubloov1.CancelPairingResponse{}, a.pairings.Cancel(r.Context(), r.PathValue("code_id"))
	}))
	mux.HandleFunc("GET /v1/admin/users", a.serve(func(r *http.Request) (proto.Message, error) {
		listed, err := a.people.ListUsers(r.Context())
		return &hubloov1.ListUsersResponse{Users: listed}, err
	}))
	mux.HandleFunc("DELETE /v1/admin/users/{user_id}", a.serve(func(r *http.Request) (proto.Message, error) {
		// A removal half done when the command is interrupted would leave the person half there.
		return &hubloov1.RemoveUserResponse{}, a.people.RemoveUser(context.WithoutCancel(r.Context()), r.PathValue("user_id"))
	}))
	mux.HandleFunc("/", a.enc.notFound)
	// Only the handler of the socket marks its requests local: should these routes ever be served
	// elsewhere, they refuse every request.
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !identity.IsLocal(r.Context()) {
			a.enc.log.Warn().Str("path", r.URL.Path).Msg("refuse an administration not marked local")
			a.enc.error(w, r, http.StatusForbidden, "PERMISSION_DENIED", "the administration is served on the socket alone")
			return
		}
		mux.ServeHTTP(w, r)
	})
}

// serve answers a route: the message fn returns, or the envelope of its error.
func (a adminRoutes) serve(fn func(r *http.Request) (proto.Message, error)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		msg, err := fn(r)
		if err == nil {
			a.enc.message(w, r, http.StatusOK, msg)
			return
		}
		for _, f := range adminFailures {
			if errors.Is(err, f.err) {
				message := f.message
				if message == "" {
					message = reason(err, f.err.Error())
				}
				a.enc.error(w, r, f.status, f.err.Error(), message)
				return
			}
		}
		a.enc.failure(w, r, err, "answer "+r.Pattern)
	}
}
