package api

import (
	"crypto/sha256"
	"errors"
	"net/http"

	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/stream"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// addKeyContext opens what the proof of possession of a new key signs, so that the signature
// proves nothing else.
const addKeyContext = "hubloo-add-key-v1"

// keyRoutes serve the routes of the keys of AccessService, for the person the request acts for.
type keyRoutes struct {
	keys     user.KeyRepository
	machines machine.MachineService
	events   stream.Stream
	enc      encoder
}

// register serves the routes on mux once users resolved the person of each request, and returns
// their patterns.
func (k keyRoutes) register(mux *http.ServeMux, users identity.Identity) []string {
	patterns := map[string]http.HandlerFunc{
		"GET /v1/keys":             k.list,
		"POST /v1/keys":            k.add,
		"DELETE /v1/keys/{key_id}": k.revoke,
	}
	served := make([]string, 0, len(patterns))
	for pattern, handler := range patterns {
		mux.Handle(pattern, authenticated(users, k.enc, handler))
		served = append(served, pattern)
	}
	return served
}

// user returns the person authenticated put in the context of the request, having answered the
// request when there is none.
func (k keyRoutes) user(w http.ResponseWriter, r *http.Request) (string, bool) {
	userID, err := identity.UserFrom(r.Context())
	if err != nil {
		k.enc.unauthenticated(w, r)
		return "", false
	}
	return userID, true
}

func (k keyRoutes) list(w http.ResponseWriter, r *http.Request) {
	userID, ok := k.user(w, r)
	if !ok {
		return
	}
	listed, err := k.keys.List(r.Context(), userID)
	if err != nil {
		k.enc.failure(w, r, err, "list the keys")
		return
	}
	resp := &hubloov1.ListKeysResponse{Keys: make([]*hubloov1.UserKey, 0, len(listed))}
	for _, key := range listed {
		resp.Keys = append(resp.Keys, userKey(key))
	}
	k.enc.message(w, r, http.StatusOK, resp)
}

// add registers a new key of the person once it proves it holds its private half, for this machine
// and this person: a proof made for another cannot be replayed here.
func (k keyRoutes) add(w http.ResponseWriter, r *http.Request) {
	userID, ok := k.user(w, r)
	if !ok {
		return
	}
	var req hubloov1.AddKeyRequest
	if err := decode(r, &req); err != nil {
		k.enc.error(w, r, http.StatusBadRequest, "INVALID_ARGUMENT", "the body is not an AddKeyRequest")
		return
	}
	// A key of another curve, or a P-256 key in another encoding than its standard one, which would
	// give it another key id, is refused as any key that does not parse.
	keyID, err := p256.KeyID(req.GetPublicKey())
	if err != nil {
		k.enc.error(w, r, http.StatusBadRequest, "INVALID_ARGUMENT",
			"the key is not the standard DER of the SubjectPublicKeyInfo of an ECDSA P-256 key")
		return
	}
	public, _ := p256.ParsePublicKey(req.GetPublicKey()) // KeyID parsed it already
	got, err := k.machines.Get(r.Context())
	if err != nil {
		k.enc.failure(w, r, err, "read the machine")
		return
	}
	digest := sha256.Sum256([]byte(addKeyContext + got.GetId() + userID + keyID))
	if !p256.Verify(public, digest[:], req.GetProof()) {
		k.enc.error(w, r, http.StatusBadRequest, "INVALID_ARGUMENT", "the proof of possession of the key does not verify")
		return
	}
	added, err := k.keys.Add(r.Context(), userID, req.GetPublicKey())
	switch {
	case errors.Is(err, user.ErrKeyExists):
		k.enc.error(w, r, http.StatusConflict, user.ErrKeyExists.Error(), "the key is held by another person, or revoked")
	case errors.Is(err, user.ErrNotFound):
		k.enc.error(w, r, http.StatusNotFound, user.ErrNotFound.Error(), "the person does not exist")
	case err != nil:
		k.enc.failure(w, r, err, "register a key")
	default:
		k.enc.message(w, r, http.StatusOK, &hubloov1.AddKeyResponse{Key: userKey(added)})
	}
}

// revoke revokes a key of the person, then closes their streams: one may be open with that key.
func (k keyRoutes) revoke(w http.ResponseWriter, r *http.Request) {
	userID, ok := k.user(w, r)
	if !ok {
		return
	}
	err := k.keys.Revoke(r.Context(), userID, r.PathValue("key_id"))
	switch {
	case errors.Is(err, user.ErrKeyNotFound):
		k.enc.error(w, r, http.StatusNotFound, user.ErrKeyNotFound.Error(), "the person holds no such key")
	case errors.Is(err, user.ErrLastKey):
		k.enc.error(w, r, http.StatusConflict, user.ErrLastKey.Error(), "the last key of a person is never revoked")
	case err != nil:
		k.enc.failure(w, r, err, "revoke a key")
	default:
		k.events.Disconnect(userID)
		k.enc.message(w, r, http.StatusOK, &hubloov1.RevokeKeyResponse{})
	}
}

// userKey returns key as the API carries it.
func userKey(key *user.Key) *hubloov1.UserKey {
	out := &hubloov1.UserKey{KeyId: key.ID, PublicKey: key.PublicKey, CreateTime: timestamppb.New(key.CreateTime)}
	if !key.LastUsedTime.IsZero() {
		out.LastUsedTime = timestamppb.New(key.LastUsedTime)
	}
	return out
}
