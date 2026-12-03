package pairingtest

import (
	"context"
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/user"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// ServerKeyID is the key id of the service of an Env.
const ServerKeyID = "tNM7yOTmF5_dyl4MmD4yssKDw3WPOQM0yuXbPo0rUmw"

// PublicURL is the address of the service of an Env.
const PublicURL = "https://100.96.140.41:7443"

// Machine is the machine of an Env.
var Machine = &hubloov1.Machine{Id: "mch_01kbmz3t7ffqxbzvsd0e8h6p2c", Name: "turing", ApiVersions: []string{"v1"}}

// Env is what a Pairing pairs with: the users of a SQLite database, keys in memory, a service whose
// signing key has the key id ServerKeyID, the machine Machine and a clock the test moves.
type Env struct {
	Users     user.UserRepository
	Keys      *Keys
	Server    *Server
	Machines  *Machines
	Clock     *Clock
	PublicURL string
	Mode      hubloov1.NetworkMode
}

// NewEnv returns a new Env in mtls mode, its users and keys empty.
func NewEnv(t *testing.T) *Env {
	t.Helper()
	return &Env{
		Users:     usersqlite.New(sqlitetest.Open(t)),
		Keys:      NewKeys(),
		Server:    &Server{},
		Machines:  &Machines{},
		Clock:     &Clock{now: time.Unix(1_764_769_200, 0).UTC()},
		PublicURL: PublicURL,
		Mode:      hubloov1.NetworkMode_NETWORK_MODE_MTLS,
	}
}

// Clock is a clock that moves when told.
type Clock struct {
	mu  sync.Mutex
	now time.Time
}

// Now returns the time of the clock.
func (c *Clock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

// Advance moves the clock by d.
func (c *Clock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.now = c.now.Add(d)
}

// Server is a serverkey.ServerKey that knows its key id only; Err fails every call.
type Server struct {
	Err error
}

// KeyID returns ServerKeyID.
func (s *Server) KeyID(context.Context) (string, error) { return ServerKeyID, s.Err }

// Keys fails: an Env signs nothing.
func (s *Server) Keys(context.Context) (*hubloov1.ServerKeys, error) { return nil, errUnused }

// Sign fails: an Env signs nothing.
func (s *Server) Sign(context.Context, []byte) ([]byte, error) { return nil, errUnused }

// Signer fails: an Env serves no TLS.
func (s *Server) Signer(context.Context) (crypto.Signer, error) { return nil, errUnused }

// Open fails: an Env opens nothing.
func (s *Server) Open(context.Context, []byte, string) ([]byte, error) { return nil, errUnused }

var errUnused = errors.New("not used by the pairing")

// Machines is a machine.MachineService answering Machine; Err fails it.
type Machines struct {
	Err error
}

// Get returns Machine.
func (m *Machines) Get(context.Context) (*hubloov1.Machine, error) {
	if m.Err != nil {
		return nil, m.Err
	}
	return Machine, nil
}

// Prove fails: a pairing proves nothing.
func (m *Machines) Prove(context.Context, []byte) ([]byte, error) { return nil, errUnused }

// Keys is a user.KeyRepository in memory; Err fails every call.
type Keys struct {
	mu      sync.Mutex
	keys    []*user.Key
	revoked map[string]bool
	Err     error
}

// NewKeys returns an empty Keys.
func NewKeys() *Keys {
	return &Keys{revoked: map[string]bool{}}
}

// Add registers publicKey for the user: the key as it is when the user holds it already,
// ErrKeyExists when another user holds it or it was revoked.
func (k *Keys) Add(_ context.Context, userID string, publicKey []byte) (*user.Key, error) {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.Err != nil {
		return nil, k.Err
	}
	keyID, err := p256.KeyID(publicKey)
	if err != nil {
		return nil, err //nolint:wrapcheck // a fake
	}
	if k.revoked[keyID] {
		return nil, user.ErrKeyExists
	}
	for _, key := range k.keys {
		if key.ID == keyID && key.UserID == userID {
			return key, nil
		}
		if key.ID == keyID {
			return nil, user.ErrKeyExists
		}
	}
	key := &user.Key{ID: keyID, UserID: userID, PublicKey: publicKey, CreateTime: time.Now()}
	k.keys = append(k.keys, key)
	return key, nil
}

// Find returns the key keyID unless it was revoked.
func (k *Keys) Find(_ context.Context, keyID string) (*user.Key, error) {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.Err != nil {
		return nil, k.Err
	}
	for _, key := range k.keys {
		if key.ID == keyID && !k.revoked[keyID] {
			return key, nil
		}
	}
	return nil, user.ErrKeyNotFound
}

// List returns the keys of the user that are not revoked.
func (k *Keys) List(_ context.Context, userID string) ([]*user.Key, error) {
	k.mu.Lock()
	defer k.mu.Unlock()
	var keys []*user.Key
	for _, key := range k.keys {
		if key.UserID == userID && !k.revoked[key.ID] {
			keys = append(keys, key)
		}
	}
	return keys, k.Err
}

// Revoke revokes a key of the user.
func (k *Keys) Revoke(_ context.Context, userID, keyID string) error {
	k.mu.Lock()
	defer k.mu.Unlock()
	for _, key := range k.keys {
		if key.ID == keyID && key.UserID == userID && !k.revoked[keyID] {
			k.revoked[keyID] = true
			return nil
		}
	}
	return user.ErrKeyNotFound
}

// RevokeAll revokes every key of the user.
func (k *Keys) RevokeAll(_ context.Context, userID string) error {
	k.mu.Lock()
	defer k.mu.Unlock()
	for _, key := range k.keys {
		if key.UserID == userID {
			k.revoked[key.ID] = true
		}
	}
	return k.Err
}

// DeleteAll deletes every key of the user, the revoked ones included.
func (k *Keys) DeleteAll(_ context.Context, userID string) error {
	k.mu.Lock()
	defer k.mu.Unlock()
	kept := k.keys[:0]
	for _, key := range k.keys {
		if key.UserID == userID {
			delete(k.revoked, key.ID)
			continue
		}
		kept = append(kept, key)
	}
	k.keys = kept
	return k.Err
}

// Touch does nothing.
func (k *Keys) Touch(context.Context, string, time.Time) error { return k.Err }

// Person is the key of a person: its private half signs, its public half is paired.
type Person struct {
	Private   *ecdsa.PrivateKey
	PublicKey []byte
	KeyID     string
}

// NewPerson returns a new person with a new P-256 key.
func NewPerson(t *testing.T) Person {
	t.Helper()
	private, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	der, err := p256.MarshalPublicKey(&private.PublicKey)
	require.NoError(t, err)
	keyID, err := p256.KeyID(der)
	require.NoError(t, err)
	return Person{Private: private, PublicKey: der, KeyID: keyID}
}
