// Package memory keeps the pairing codes in the memory of the service: a restart forgets them.
package memory

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/rs/zerolog"
	"go.uber.org/fx"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/config"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/pairing"
	"github.com/hubloo/hubloo/internal/serverkey"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/id"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// Module provides the Pairing of the configuration.
var Module = fx.Module("pairing.memory", fx.Provide(func(
	cfg config.Config, users user.UserRepository, keys user.KeyRepository, server serverkey.ServerKey,
	machines machine.MachineService, log zerolog.Logger,
) pairing.Pairing {
	return New(Options{PublicURL: cfg.PublicURL, Mode: Mode(cfg.Network)}, users, keys, server, machines, log)
}))

// maxDeviceName bounds the name of a device the logs hold.
const maxDeviceName = 64

// Mode is the mode a pairing code carries for a network mode of the configuration; unspecified
// while the network is off.
func Mode(network config.Network) hubloov1.NetworkMode {
	switch network {
	case config.NetworkMTLS:
		return hubloov1.NetworkMode_NETWORK_MODE_MTLS
	case config.NetworkCloudflare:
		return hubloov1.NetworkMode_NETWORK_MODE_CLOUDFLARE
	case config.NetworkOff:
		return hubloov1.NetworkMode_NETWORK_MODE_UNSPECIFIED
	default:
		return hubloov1.NetworkMode_NETWORK_MODE_UNSPECIFIED
	}
}

// Options tune the codes; only PublicURL and Mode have no default.
type Options struct {
	// PublicURL is the address the codes carry.
	PublicURL string
	// Mode is the network mode the codes carry; unspecified refuses to make one.
	Mode hubloov1.NetworkMode
	// Now is the clock; time.Now when nil.
	Now func() time.Time
	// Random gives the secrets; crypto/rand when nil.
	Random io.Reader
	// NewID gives the identifiers of the codes; a new TypeID when nil.
	NewID func() (string, error)
}

// code is a pairing code and where it stands.
type code struct {
	id          string
	secret      []byte
	serverKeyID string
	expire      time.Time
	state       hubloov1.PairingState
	// finished is when the code stopped being pending.
	finished time.Time
	wrong    int
	// refused is a code consumed by a valid proof whose key the service then refused.
	refused bool
	// userID is the existing person the code gives a key to, or the new person once paired.
	userID string
	// userName is the name of the person; empty for a code without a name until it is used.
	userName string
}

type memory struct {
	opts     Options
	users    user.UserRepository
	keys     user.KeyRepository
	server   serverkey.ServerKey
	machines machine.MachineService
	log      zerolog.Logger

	// mu guards codes, and is held through a pairing, so that a code is consumed once.
	mu    sync.Mutex
	codes map[string]*code
}

// New returns the Pairing keeping its codes in memory, pairing the people of users with the keys
// of keys.
func New(
	opts Options, users user.UserRepository, keys user.KeyRepository, server serverkey.ServerKey,
	machines machine.MachineService, log zerolog.Logger,
) pairing.Pairing {
	if opts.Now == nil {
		opts.Now = time.Now
	}
	if opts.Random == nil {
		opts.Random = rand.Reader
	}
	if opts.NewID == nil {
		opts.NewID = func() (string, error) { return id.New(pairing.IDPrefix) }
	}
	return &memory{
		opts: opts, users: users, keys: keys, server: server, machines: machines, log: log,
		codes: map[string]*code{},
	}
}

func (m *memory) Create(ctx context.Context, req *hubloov1.CreatePairingRequest) (*hubloov1.CreatePairingResponse, error) {
	if m.opts.Mode == hubloov1.NetworkMode_NETWORK_MODE_UNSPECIFIED {
		return nil, pairing.ErrNetworkOff
	}
	if m.opts.PublicURL == "" {
		return nil, pairing.ErrNoPublicURL
	}
	// The first user is the default one, whom the socket serves: it exists before any person.
	if _, err := m.users.EnsureDefault(ctx); err != nil {
		return nil, fmt.Errorf("ensure the default user: %w", err)
	}
	c := &code{state: hubloov1.PairingState_PAIRING_STATE_PENDING}
	switch target := req.GetTarget().(type) {
	case *hubloov1.CreatePairingRequest_NewUserName:
		if !pairing.ValidName(target.NewUserName) {
			return nil, fmt.Errorf("%w: a name has 1 to %d characters among a-z, 0-9, '-', '_' and '.', "+
				"the first neither '-' nor '.'", pairing.ErrInvalidArgument, pairing.MaxNameLength)
		}
		c.userName = target.NewUserName
	case *hubloov1.CreatePairingRequest_ExistingUserName:
		existing, err := m.users.FindByName(ctx, target.ExistingUserName)
		if err != nil {
			return nil, fmt.Errorf("find the person to pair: %w", err)
		}
		c.userID, c.userName = existing.ID, existing.Name
	default:
		// Without a target, the code names nobody: Pair names the person.
	}
	serverKeyID, err := m.server.KeyID(ctx)
	if err != nil {
		return nil, fmt.Errorf("read the key of the service: %w", err)
	}
	c.serverKeyID = serverKeyID
	if c.id, err = m.opts.NewID(); err != nil {
		return nil, fmt.Errorf("make the identifier of a code: %w", err)
	}
	c.secret = make([]byte, pairing.SecretSize)
	if _, err := io.ReadFull(m.opts.Random, c.secret); err != nil {
		return nil, fmt.Errorf("make the secret of a code: %w", err)
	}
	text, err := pairing.EncodeCode(&hubloov1.PairingCode{
		Address: m.opts.PublicURL, Mode: m.opts.Mode, ServerKeyId: serverKeyID, CodeId: c.id, Secret: c.secret,
	})
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	// The names are checked under the lock a pairing holds as it names a person, so that a code
	// never takes a name a person got meanwhile.
	m.mu.Lock()
	defer m.mu.Unlock()
	now := m.opts.Now()
	m.prune(now)
	pending := 0
	for _, other := range m.codes {
		if !other.pending(now) {
			continue
		}
		pending++
		if c.named() && other.named() && other.userName == c.userName {
			return nil, user.ErrNameTaken
		}
	}
	if c.named() {
		if err := m.checkFree(ctx, c.userName); err != nil {
			return nil, err
		}
	}
	if pending >= pairing.MaxPending {
		return nil, pairing.ErrTooMany
	}
	c.expire = now.Add(pairing.Lifetime)
	m.codes[c.id] = c
	m.log.Info().Str("code_id", c.id).Bool("new_user", c.userID == "").Msg("made a pairing code")
	return &hubloov1.CreatePairingResponse{Code: text, Pairing: c.view()}, nil
}

// checkFree refuses a name a person goes by.
func (m *memory) checkFree(ctx context.Context, name string) error {
	_, err := m.users.FindByName(ctx, name)
	if err == nil {
		return user.ErrNameTaken
	}
	if !errors.Is(err, user.ErrNotFound) {
		return fmt.Errorf("find a person by name: %w", err)
	}
	return nil
}

// prune forgets the codes no longer readable.
func (m *memory) prune(now time.Time) {
	for codeID, c := range m.codes {
		if !c.readable(now) {
			delete(m.codes, codeID)
		}
	}
}

// find returns the code codeID while it is readable at now.
func (m *memory) find(codeID string, now time.Time) (*code, error) {
	c, ok := m.codes[codeID]
	if !ok || !c.readable(now) {
		return nil, pairing.ErrNotFound
	}
	return c, nil
}

func (m *memory) Get(_ context.Context, codeID string) (*hubloov1.Pairing, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	c, err := m.find(codeID, m.opts.Now())
	if err != nil {
		return nil, err
	}
	return c.view(), nil
}

func (m *memory) Cancel(_ context.Context, codeID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	now := m.opts.Now()
	c, err := m.find(codeID, now)
	if err != nil {
		return err
	}
	if !c.pending(now) {
		return pairing.ErrNotPending
	}
	c.end(hubloov1.PairingState_PAIRING_STATE_CANCELLED, now)
	m.log.Info().Str("code_id", c.id).Msg("cancelled a pairing code")
	return nil
}

func (m *memory) CancelUser(_ context.Context, userID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	now := m.opts.Now()
	for _, c := range m.codes {
		if c.userID == userID && c.pending(now) {
			c.end(hubloov1.PairingState_PAIRING_STATE_CANCELLED, now)
			m.log.Info().Str("code_id", c.id).Msg("cancelled a pairing code of a person removed")
		}
	}
	return nil
}

func (m *memory) Pending() bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	now := m.opts.Now()
	for _, c := range m.codes {
		if c.pending(now) {
			return true
		}
	}
	return false
}

func (m *memory) Pair(ctx context.Context, req *hubloov1.PairRequest, peer transport.Peer) (*hubloov1.PairResponse, error) {
	// The proof names the key as it was sent: it is checked before the key is read, so that
	// nothing is learnt without the secret.
	sum := sha256.Sum256(req.GetPublicKey())
	personKeyID := base64.RawURLEncoding.EncodeToString(sum[:])
	m.mu.Lock()
	defer m.mu.Unlock()
	log := m.log.With().Str("address", peer.Address).Logger()
	now := m.opts.Now()
	c, ok := m.codes[req.GetCodeId()]
	if !ok || !c.pending(now) {
		// The identifier the client sent is never logged: it may be anything, of any size.
		log.Warn().Msg("refuse a pairing: no such code pending")
		return nil, pairing.ErrRefused
	}
	log = log.With().Str("code_id", c.id).Logger()
	if !hmac.Equal(pairing.Proof(c.secret, c.id, c.serverKeyID, personKeyID), req.GetProof()) {
		c.wrong++
		if c.wrong >= pairing.MaxWrongProofs {
			c.end(hubloov1.PairingState_PAIRING_STATE_BURNT, now)
		}
		log.Warn().Int("wrong_proofs", c.wrong).Msg("refuse a pairing: wrong proof")
		return nil, pairing.ErrRefused
	}
	if peer.Certified && !bytes.Equal(peer.Key, req.GetPublicKey()) {
		log.Warn().Msg("refuse a pairing: the client certificate does not hold the key paired")
		return nil, pairing.ErrRefused
	}
	// A valid proof consumes the code, whatever follows; until the person holds the key, the code
	// names nobody.
	c.end(hubloov1.PairingState_PAIRING_STATE_USED, now)
	c.refused = true
	paired, machineOf, err := m.pair(ctx, c, req.GetPublicKey(), req.GetDisplayName(), now)
	if err != nil {
		log.Warn().Err(err).Msg("refuse a pairing after its proof")
		return nil, err
	}
	c.userID, c.userName, c.refused = paired.ID, paired.Name, false
	log.Info().Str("user_id", paired.ID).Str("device", deviceName(req.GetDeviceName())).Msg("paired a key")
	return &hubloov1.PairResponse{User: &hubloov1.User{Id: paired.ID, Name: paired.Name}, Machine: machineOf}, nil
}

// pair reads the key and the machine, then registers the key for the person of c, creating them
// for a code of a new person, named after displayName for a code without a name. A key the person
// holds already is theirs again, as is a key anyone holds for a code without a name; a key held by
// anyone else, or revoked, is refused, as is a person removed since the code was made.
func (m *memory) pair(
	ctx context.Context, c *code, publicKey []byte, displayName string, now time.Time,
) (*user.User, *hubloov1.Machine, error) {
	keyID, err := p256.KeyID(publicKey)
	if err != nil {
		return nil, nil, fmt.Errorf("%w: the public key is not the DER of a P-256 key", pairing.ErrInvalidArgument)
	}
	// The machine is read first: once the key is registered, the pairing is done.
	machineOf, err := m.machines.Get(ctx)
	if err != nil {
		return nil, nil, fmt.Errorf("read the machine: %w", err)
	}
	person, err := m.register(ctx, c, publicKey, keyID, displayName, now)
	if errors.Is(err, user.ErrNotFound) {
		return nil, nil, fmt.Errorf("the person was removed: %w", pairing.ErrRefused)
	}
	if err != nil {
		return nil, nil, err
	}
	return person, machineOf, nil
}

// register registers the key for the person of c, creating them for a code of a new person.
func (m *memory) register(
	ctx context.Context, c *code, publicKey []byte, keyID, displayName string, now time.Time,
) (*user.User, error) {
	if c.userID != "" {
		person, err := m.users.Get(ctx, c.userID)
		if err != nil {
			return nil, fmt.Errorf("find the person to pair: %w", err)
		}
		if _, err := m.keys.Add(ctx, person.ID, publicKey); err != nil {
			return nil, fmt.Errorf("register the key: %w", err)
		}
		return person, nil
	}
	// A key someone holds is refused before the person is created, or, for a code without a name,
	// pairs its holder again; one revoked is refused only by Add.
	switch held, err := m.keys.Find(ctx, keyID); {
	case err == nil && c.userName == "":
		holder, err := m.users.Get(ctx, held.UserID)
		if err != nil {
			return nil, fmt.Errorf("find the person who holds the key: %w", err)
		}
		return holder, nil
	case err == nil:
		return nil, user.ErrKeyExists
	case !errors.Is(err, user.ErrKeyNotFound):
		return nil, fmt.Errorf("find the key to pair: %w", err)
	}
	name := c.userName
	if name == "" {
		var err error
		if name, err = m.nameOf(ctx, displayName, now); err != nil {
			return nil, err
		}
	}
	person, err := m.users.Create(ctx, name)
	if err != nil {
		return nil, fmt.Errorf("create the person: %w", err)
	}
	if _, err := m.keys.Add(ctx, person.ID, publicKey); err != nil {
		// The person is removed even when the client left: they would hold no key otherwise.
		if removeErr := m.users.Remove(context.WithoutCancel(ctx), person.ID); removeErr != nil {
			m.log.Error().Err(removeErr).Str("user_id", person.ID).Msg("remove a person left without a key")
		}
		return nil, fmt.Errorf("register the key: %w", err)
	}
	return person, nil
}

// nameOf returns the name of the new person displayName names, unique among the people and the
// codes of a new person pending at now; m.mu is held.
func (m *memory) nameOf(ctx context.Context, displayName string, now time.Time) (string, error) {
	people, err := m.users.List(ctx)
	if err != nil {
		return "", fmt.Errorf("list the people: %w", err)
	}
	taken := make(map[string]bool, len(people)+len(m.codes))
	for _, person := range people {
		taken[person.Name] = true
	}
	for _, other := range m.codes {
		if other.named() && other.pending(now) {
			taken[other.userName] = true
		}
	}
	return pairing.NameOf(displayName, taken), nil
}

// named tells whether c makes a new person it names.
func (c *code) named() bool {
	return c.userID == "" && c.userName != ""
}

// pending tells whether c is pending at now, marking it expired once its time passed.
func (c *code) pending(now time.Time) bool {
	if c.state == hubloov1.PairingState_PAIRING_STATE_PENDING && !now.Before(c.expire) {
		c.end(hubloov1.PairingState_PAIRING_STATE_EXPIRED, c.expire)
	}
	return c.state == hubloov1.PairingState_PAIRING_STATE_PENDING
}

// readable tells whether c may still be read at now: while pending, and for pairing.Readable once
// it finished.
func (c *code) readable(now time.Time) bool {
	return c.pending(now) || now.Sub(c.finished) <= pairing.Readable
}

// end puts c in a final state at at and forgets its secret.
func (c *code) end(state hubloov1.PairingState, at time.Time) {
	c.state = state
	c.finished = at
	clear(c.secret)
	c.secret = nil
}

// view is c as the administrator sees it, without its secret; a code consumed by a key the service
// refused names nobody.
func (c *code) view() *hubloov1.Pairing {
	view := &hubloov1.Pairing{
		CodeId:     c.id,
		State:      c.state,
		ExpireTime: timestamppb.New(c.expire),
		User:       &hubloov1.User{Id: c.userID, Name: c.userName},
	}
	if c.refused {
		view.User.Id = ""
	}
	return view
}

// deviceName is the name of a device as the logs hold it: its first characters, without control
// characters.
func deviceName(name string) string {
	name = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return -1
		}
		return r
	}, name)
	if runes := []rune(name); len(runes) > maxDeviceName {
		return string(runes[:maxDeviceName])
	}
	return name
}
