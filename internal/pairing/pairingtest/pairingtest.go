// Package pairingtest is the contract every Pairing passes.
package pairingtest

import (
	"crypto/sha256"
	"encoding/base64"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/pairing"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Run runs the contract against the pairings open returns, each new, pairing with env.
func Run(t *testing.T, open func(t *testing.T, env *Env) pairing.Pairing) {
	t.Helper()

	t.Run("makes a code for a new person", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		assert.False(t, p.Pending())

		created := create(t, p, "antoine")

		code, err := pairing.DecodeCode(created.GetCode())
		require.NoError(t, err)
		assert.Equal(t, PublicURL, code.GetAddress())
		assert.Equal(t, hubloov1.NetworkMode_NETWORK_MODE_MTLS, code.GetMode())
		assert.Equal(t, ServerKeyID, code.GetServerKeyId())
		assert.True(t, id.HasPrefix(code.GetCodeId(), pairing.IDPrefix))
		assert.Len(t, code.GetSecret(), pairing.SecretSize)
		got := created.GetPairing()
		assert.Equal(t, code.GetCodeId(), got.GetCodeId())
		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_PENDING, got.GetState())
		assert.Equal(t, env.Clock.Now().Add(pairing.Lifetime), got.GetExpireTime().AsTime())
		assert.Equal(t, "antoine", got.GetUser().GetName())
		assert.Empty(t, got.GetUser().GetId(), "nobody yet")
		assert.True(t, p.Pending())
		read, err := p.Get(t.Context(), code.GetCodeId())
		require.NoError(t, err)
		assert.True(t, proto.Equal(got, read))
	})

	t.Run("gives each code its own identifier and secret", func(t *testing.T) {
		p := open(t, NewEnv(t))

		first, err := pairing.DecodeCode(create(t, p, "antoine").GetCode())
		require.NoError(t, err)
		second, err := pairing.DecodeCode(create(t, p, "leo").GetCode())
		require.NoError(t, err)

		assert.NotEqual(t, first.GetCodeId(), second.GetCodeId())
		assert.NotEqual(t, first.GetSecret(), second.GetSecret())
	})

	t.Run("makes the default user before any person", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		person := NewPerson(t)

		created := create(t, p, "antoine")
		paired := pair(t, p, created, person, transport.Peer{})

		def, err := env.Users.EnsureDefault(t.Context())
		require.NoError(t, err)
		assert.Equal(t, user.DefaultName, def.Name)
		assert.NotEqual(t, def.ID, paired.GetUser().GetId())
	})

	t.Run("refuses to make a code without the public address or the network", func(t *testing.T) {
		env := NewEnv(t)
		env.PublicURL = ""
		_, err := open(t, env).Create(t.Context(), newUser("antoine"))
		require.ErrorIs(t, err, pairing.ErrNoPublicURL)

		env = NewEnv(t)
		env.Mode = hubloov1.NetworkMode_NETWORK_MODE_UNSPECIFIED
		_, err = open(t, env).Create(t.Context(), newUser("antoine"))
		require.ErrorIs(t, err, pairing.ErrNetworkOff)
	})

	t.Run("refuses a name a person goes by or a pending code takes", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		_, err := env.Users.EnsureDefault(t.Context())
		require.NoError(t, err)
		_, err = env.Users.Create(t.Context(), "leo")
		require.NoError(t, err)
		create(t, p, "antoine")

		_, taken := p.Create(t.Context(), newUser("leo"))
		_, pending := p.Create(t.Context(), newUser("antoine"))
		_, defaultName := p.Create(t.Context(), newUser(user.DefaultName))

		require.ErrorIs(t, taken, user.ErrNameTaken)
		require.ErrorIs(t, pending, user.ErrNameTaken)
		require.ErrorIs(t, defaultName, user.ErrNameTaken)
	})

	t.Run("takes a name again once the code that took it ended", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		first := create(t, p, "antoine")
		require.NoError(t, p.Cancel(t.Context(), first.GetPairing().GetCodeId()))

		second, err := p.Create(t.Context(), newUser("antoine"))

		require.NoError(t, err)
		assert.NotEqual(t, first.GetPairing().GetCodeId(), second.GetPairing().GetCodeId())
	})

	t.Run("refuses a name that is not valid", func(t *testing.T) {
		p := open(t, NewEnv(t))
		for _, name := range []string{"", "Antoine", "a b", "léo", "-h", "..", strings.Repeat("a", pairing.MaxNameLength+1)} {
			_, err := p.Create(t.Context(), newUser(name))

			require.ErrorIs(t, err, pairing.ErrInvalidArgument, "%q", name)
		}
		assert.False(t, p.Pending())
	})

	t.Run("makes codes that name nobody", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)

		first := createUnnamed(t, p)
		second := createUnnamed(t, p)

		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_PENDING, first.GetPairing().GetState())
		assert.Empty(t, first.GetPairing().GetUser().GetName(), "named as they pair")
		assert.Empty(t, first.GetPairing().GetUser().GetId())
		assert.NotEqual(t, first.GetPairing().GetCodeId(), second.GetPairing().GetCodeId())
		assert.True(t, p.Pending())
		def, err := env.Users.EnsureDefault(t.Context())
		require.NoError(t, err)
		assert.Equal(t, user.DefaultName, def.Name, "the default user first")
	})

	t.Run("names a new person after the display name of their app", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		person := NewPerson(t)
		created := createUnnamed(t, p)
		req := request(t, created, person)
		req.DisplayName = "Hélène"

		paired, err := p.Pair(t.Context(), req, transport.Peer{})
		require.NoError(t, err)

		assert.Equal(t, "helene", paired.GetUser().GetName())
		found, err := env.Users.FindByName(t.Context(), "helene")
		require.NoError(t, err)
		assert.Equal(t, found.ID, paired.GetUser().GetId())
		key, err := env.Keys.Find(t.Context(), person.KeyID)
		require.NoError(t, err)
		assert.Equal(t, found.ID, key.UserID)
		got, err := p.Get(t.Context(), created.GetPairing().GetCodeId())
		require.NoError(t, err)
		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_USED, got.GetState())
		assert.Equal(t, found.ID, got.GetUser().GetId())
		assert.Equal(t, "helene", got.GetUser().GetName())
	})

	t.Run("names a new person apart from the people and the names pending codes take", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		_, err := env.Users.EnsureDefault(t.Context())
		require.NoError(t, err)
		_, err = env.Users.Create(t.Context(), "maxime")
		require.NoError(t, err)
		create(t, p, "maxime-2")
		removed, err := env.Users.Create(t.Context(), "maxime-3")
		require.NoError(t, err)
		require.NoError(t, env.Users.Remove(t.Context(), removed.ID))

		names := make([]string, 0, 3)
		for _, displayName := range []string{"Maxime", "maxime", "  MAXIME "} {
			req := request(t, createUnnamed(t, p), NewPerson(t))
			req.DisplayName = displayName
			paired, err := p.Pair(t.Context(), req, transport.Peer{})
			require.NoError(t, err)
			names = append(names, paired.GetUser().GetName())
		}

		assert.Equal(t, []string{"maxime-3", "maxime-4", "maxime-5"}, names, "the name of a person removed serves again")
	})

	t.Run("names a new person whose app sends no display name", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)

		first := pair(t, p, createUnnamed(t, p), NewPerson(t), transport.Peer{})
		second := pair(t, p, createUnnamed(t, p), NewPerson(t), transport.Peer{})

		assert.Equal(t, pairing.FallbackName, first.GetUser().GetName())
		assert.Equal(t, pairing.FallbackName+"-2", second.GetUser().GetName())
	})

	t.Run("refuses a name a person got from their app", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		req := request(t, createUnnamed(t, p), NewPerson(t))
		req.DisplayName = "Antoine"
		_, err := p.Pair(t.Context(), req, transport.Peer{})
		require.NoError(t, err)

		_, err = p.Create(t.Context(), newUser("antoine"))

		require.ErrorIs(t, err, user.ErrNameTaken)
	})

	t.Run("gives a key a person holds back to them with a code without a name", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		person, owner := NewPerson(t), NewPerson(t)
		antoine := pair(t, p, create(t, p, "antoine"), person, transport.Peer{})
		def, err := env.Users.EnsureDefault(t.Context())
		require.NoError(t, err)
		_, err = env.Keys.Add(t.Context(), def.ID, owner.PublicKey)
		require.NoError(t, err)
		created := createUnnamed(t, p)
		req := request(t, created, person)
		req.DisplayName = "Someone Else"

		again, err := p.Pair(t.Context(), req, transport.Peer{})
		require.NoError(t, err)
		mine := pair(t, p, createUnnamed(t, p), owner, transport.Peer{})

		assert.Equal(t, antoine.GetUser().GetId(), again.GetUser().GetId())
		assert.Equal(t, "antoine", again.GetUser().GetName())
		assert.True(t, proto.Equal(Machine, again.GetMachine()))
		assert.Equal(t, def.ID, mine.GetUser().GetId())
		assert.Equal(t, user.DefaultName, mine.GetUser().GetName())
		users, err := env.Users.List(t.Context())
		require.NoError(t, err)
		assert.Len(t, users, 2, "nobody new")
		got, err := p.Get(t.Context(), created.GetPairing().GetCodeId())
		require.NoError(t, err)
		assert.Equal(t, antoine.GetUser().GetId(), got.GetUser().GetId())
		assert.Equal(t, "antoine", got.GetUser().GetName())
	})

	t.Run("refuses a key revoked with a code without a name, creating nobody", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		person, other := NewPerson(t), NewPerson(t)
		first := pair(t, p, create(t, p, "antoine"), person, transport.Peer{})
		_, err := env.Keys.Add(t.Context(), first.GetUser().GetId(), other.PublicKey)
		require.NoError(t, err)
		require.NoError(t, env.Keys.Revoke(t.Context(), first.GetUser().GetId(), person.KeyID))
		created := createUnnamed(t, p)
		req := request(t, created, person)
		req.DisplayName = "Leo"

		_, err = p.Pair(t.Context(), req, transport.Peer{})

		require.ErrorIs(t, err, user.ErrKeyExists)
		_, err = env.Users.FindByName(t.Context(), "leo")
		require.ErrorIs(t, err, user.ErrNotFound, "nobody left behind")
		got, err := p.Get(t.Context(), created.GetPairing().GetCodeId())
		require.NoError(t, err)
		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_USED, got.GetState())
		assert.Empty(t, got.GetUser().GetId(), "names nobody")
		assert.Empty(t, got.GetUser().GetName())
	})

	t.Run("refuses a code for an unknown person", func(t *testing.T) {
		_, err := open(t, NewEnv(t)).Create(t.Context(), existingUser("nobody"))

		require.ErrorIs(t, err, user.ErrNotFound)
	})

	t.Run("pairs a new person once", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		person := NewPerson(t)
		created := create(t, p, "antoine")

		paired := pair(t, p, created, person, transport.Peer{Address: "203.0.113.7"})

		found, err := env.Users.FindByName(t.Context(), "antoine")
		require.NoError(t, err)
		assert.Equal(t, found.ID, paired.GetUser().GetId())
		assert.Equal(t, "antoine", paired.GetUser().GetName())
		assert.True(t, proto.Equal(Machine, paired.GetMachine()))
		key, err := env.Keys.Find(t.Context(), person.KeyID)
		require.NoError(t, err)
		assert.Equal(t, found.ID, key.UserID)
		assert.Equal(t, person.PublicKey, key.PublicKey)
		got, err := p.Get(t.Context(), created.GetPairing().GetCodeId())
		require.NoError(t, err)
		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_USED, got.GetState())
		assert.Equal(t, found.ID, got.GetUser().GetId())
		assert.False(t, p.Pending())

		_, again := p.Pair(t.Context(), request(t, created, person), transport.Peer{})
		require.ErrorIs(t, again, pairing.ErrRefused, "a code serves once")
	})

	t.Run("gives a key to an existing person", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		existing, err := env.Users.EnsureDefault(t.Context())
		require.NoError(t, err)
		person := NewPerson(t)
		created, err := p.Create(t.Context(), existingUser(existing.Name))
		require.NoError(t, err)
		assert.Equal(t, existing.ID, created.GetPairing().GetUser().GetId())

		paired := pair(t, p, created, person, transport.Peer{})

		assert.Equal(t, existing.ID, paired.GetUser().GetId())
		key, err := env.Keys.Find(t.Context(), person.KeyID)
		require.NoError(t, err)
		assert.Equal(t, existing.ID, key.UserID)
		users, err := env.Users.List(t.Context())
		require.NoError(t, err)
		assert.Len(t, users, 1, "nobody new")
	})

	t.Run("gives a person a key they hold already", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		person := NewPerson(t)
		first := pair(t, p, create(t, p, "antoine"), person, transport.Peer{})
		created, err := p.Create(t.Context(), existingUser("antoine"))
		require.NoError(t, err)

		again := pair(t, p, created, person, transport.Peer{})

		assert.Equal(t, first.GetUser().GetId(), again.GetUser().GetId())
	})

	t.Run("refuses a key another person holds, the code consumed", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		person := NewPerson(t)
		pair(t, p, create(t, p, "antoine"), person, transport.Peer{})
		created := create(t, p, "leo")

		_, err := p.Pair(t.Context(), request(t, created, person), transport.Peer{})

		require.ErrorIs(t, err, user.ErrKeyExists)
		_, err = env.Users.FindByName(t.Context(), "leo")
		require.ErrorIs(t, err, user.ErrNotFound, "nobody created")
		got, err := p.Get(t.Context(), created.GetPairing().GetCodeId())
		require.NoError(t, err)
		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_USED, got.GetState(), "a valid proof consumes the code")
		assert.Empty(t, got.GetUser().GetId(), "and names nobody")
		assert.Equal(t, "leo", got.GetUser().GetName())
		assert.False(t, p.Pending())
	})

	t.Run("refuses a code for a person removed since", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		_, err := env.Users.EnsureDefault(t.Context())
		require.NoError(t, err)
		removed, err := env.Users.Create(t.Context(), "antoine")
		require.NoError(t, err)
		created, err := p.Create(t.Context(), existingUser("antoine"))
		require.NoError(t, err)
		require.NoError(t, env.Users.Remove(t.Context(), removed.ID))

		_, err = p.Pair(t.Context(), request(t, created, NewPerson(t)), transport.Peer{})

		require.ErrorIs(t, err, pairing.ErrRefused)
		got, err := p.Get(t.Context(), created.GetPairing().GetCodeId())
		require.NoError(t, err)
		assert.Empty(t, got.GetUser().GetId())
	})

	t.Run("refuses a key revoked, for anyone", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		person, other := NewPerson(t), NewPerson(t)
		first := pair(t, p, create(t, p, "antoine"), person, transport.Peer{})
		_, err := env.Keys.Add(t.Context(), first.GetUser().GetId(), other.PublicKey)
		require.NoError(t, err)
		require.NoError(t, env.Keys.Revoke(t.Context(), first.GetUser().GetId(), person.KeyID))
		again, err := p.Create(t.Context(), existingUser("antoine"))
		require.NoError(t, err)

		_, mine := p.Pair(t.Context(), request(t, again, person), transport.Peer{})
		_, theirs := p.Pair(t.Context(), request(t, create(t, p, "leo"), person), transport.Peer{})

		require.ErrorIs(t, mine, user.ErrKeyExists)
		require.ErrorIs(t, theirs, user.ErrKeyExists)
		_, err = env.Users.FindByName(t.Context(), "leo")
		require.ErrorIs(t, err, user.ErrNotFound, "nobody left behind")
	})

	t.Run("keeps at most a few codes pending", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		var first *hubloov1.CreatePairingResponse
		for i := range pairing.MaxPending {
			created := create(t, p, "person"+strconv.Itoa(i))
			if first == nil {
				first = created
			}
		}

		_, err := p.Create(t.Context(), newUser("one-more"))
		require.ErrorIs(t, err, pairing.ErrTooMany)

		require.NoError(t, p.Cancel(t.Context(), first.GetPairing().GetCodeId()))
		create(t, p, "one-more")
		env.Clock.Advance(pairing.Lifetime)
		create(t, p, "after")
	})

	t.Run("keeps a code readable a while once it finished", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		used := create(t, p, "antoine")
		pair(t, p, used, NewPerson(t), transport.Peer{})
		expired := create(t, p, "leo")
		env.Clock.Advance(pairing.Lifetime)

		env.Clock.Advance(pairing.Readable - pairing.Lifetime)
		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_USED, state(t, p, used))
		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_EXPIRED, state(t, p, expired))
		env.Clock.Advance(pairing.Lifetime + time.Second)

		for _, created := range []*hubloov1.CreatePairingResponse{used, expired} {
			_, err := p.Get(t.Context(), created.GetPairing().GetCodeId())
			require.ErrorIs(t, err, pairing.ErrNotFound)
			require.ErrorIs(t, p.Cancel(t.Context(), created.GetPairing().GetCodeId()), pairing.ErrNotFound)
		}
	})

	t.Run("burns a code after too many wrong proofs", func(t *testing.T) {
		p := open(t, NewEnv(t))
		person := NewPerson(t)
		created := create(t, p, "antoine")
		wrong := request(t, created, person)
		wrong.Proof[0] ^= 1

		for range pairing.MaxWrongProofs - 1 {
			_, err := p.Pair(t.Context(), wrong, transport.Peer{})
			require.ErrorIs(t, err, pairing.ErrRefused)
		}
		assert.True(t, p.Pending(), "still pending")
		_, err := p.Pair(t.Context(), wrong, transport.Peer{})
		require.ErrorIs(t, err, pairing.ErrRefused)
		_, err = p.Pair(t.Context(), request(t, created, person), transport.Peer{})

		require.ErrorIs(t, err, pairing.ErrRefused, "the right proof comes too late")
		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_BURNT, state(t, p, created))
		assert.False(t, p.Pending())
	})

	t.Run("refuses a proof for another key, another code or another service", func(t *testing.T) {
		p := open(t, NewEnv(t))
		person, other := NewPerson(t), NewPerson(t)
		created := create(t, p, "antoine")
		code, err := pairing.DecodeCode(created.GetCode())
		require.NoError(t, err)

		for _, proof := range [][]byte{
			pairing.Proof(code.GetSecret(), code.GetCodeId(), code.GetServerKeyId(), other.KeyID),
			pairing.Proof(code.GetSecret(), "pcd_01kbmz3t7ffqxbzvsd0e8h6p2d", code.GetServerKeyId(), person.KeyID),
			pairing.Proof(code.GetSecret(), code.GetCodeId(), "another-service", person.KeyID),
			pairing.Proof(make([]byte, pairing.SecretSize), code.GetCodeId(), code.GetServerKeyId(), person.KeyID),
			nil,
		} {
			_, err := p.Pair(t.Context(), &hubloov1.PairRequest{
				CodeId: code.GetCodeId(), PublicKey: person.PublicKey, Proof: proof,
			}, transport.Peer{})

			require.ErrorIs(t, err, pairing.ErrRefused)
		}
	})

	t.Run("refuses an expired code", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		person := NewPerson(t)
		created := create(t, p, "antoine")
		env.Clock.Advance(pairing.Lifetime - time.Second)
		assert.True(t, p.Pending())

		env.Clock.Advance(time.Second)

		assert.False(t, p.Pending())
		_, err := p.Pair(t.Context(), request(t, created, person), transport.Peer{})
		require.ErrorIs(t, err, pairing.ErrRefused)
		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_EXPIRED, state(t, p, created))
	})

	t.Run("cancels a pending code", func(t *testing.T) {
		p := open(t, NewEnv(t))
		created := create(t, p, "antoine")
		codeID := created.GetPairing().GetCodeId()

		require.NoError(t, p.Cancel(t.Context(), codeID))

		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_CANCELLED, state(t, p, created))
		assert.False(t, p.Pending())
		_, err := p.Pair(t.Context(), request(t, created, NewPerson(t)), transport.Peer{})
		require.ErrorIs(t, err, pairing.ErrRefused)
		require.ErrorIs(t, p.Cancel(t.Context(), codeID), pairing.ErrNotPending)
	})

	t.Run("cancels the pending codes that give a key to a person", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		_, err := env.Users.EnsureDefault(t.Context())
		require.NoError(t, err)
		antoine, err := env.Users.Create(t.Context(), "antoine")
		require.NoError(t, err)
		forAntoine, err := p.Create(t.Context(), existingUser("antoine"))
		require.NoError(t, err)
		forLeo := create(t, p, "leo")

		require.NoError(t, p.CancelUser(t.Context(), antoine.ID))

		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_CANCELLED, state(t, p, forAntoine))
		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_PENDING, state(t, p, forLeo))
		require.NoError(t, p.CancelUser(t.Context(), "usr_01jzzzzzzzzzzzzzzzzzzzzzzz"))
	})

	t.Run("knows no code it did not make", func(t *testing.T) {
		p := open(t, NewEnv(t))
		const unknown = "pcd_01kbmz3t7ffqxbzvsd0e8h6p2d"

		_, getErr := p.Get(t.Context(), unknown)
		cancelErr := p.Cancel(t.Context(), unknown)
		_, pairErr := p.Pair(t.Context(), &hubloov1.PairRequest{CodeId: unknown, PublicKey: NewPerson(t).PublicKey}, transport.Peer{})

		require.ErrorIs(t, getErr, pairing.ErrNotFound)
		require.ErrorIs(t, cancelErr, pairing.ErrNotFound)
		require.ErrorIs(t, pairErr, pairing.ErrRefused)
	})

	t.Run("refuses a public key that is not P-256 only after a valid proof", func(t *testing.T) {
		p := open(t, NewEnv(t))
		created := create(t, p, "antoine")
		code, err := pairing.DecodeCode(created.GetCode())
		require.NoError(t, err)
		garbage := []byte("not a key")
		sum := sha256.Sum256(garbage)
		proof := pairing.Proof(code.GetSecret(), code.GetCodeId(), code.GetServerKeyId(), base64.RawURLEncoding.EncodeToString(sum[:]))

		_, wrong := p.Pair(t.Context(), &hubloov1.PairRequest{CodeId: code.GetCodeId(), PublicKey: garbage}, transport.Peer{})
		require.ErrorIs(t, wrong, pairing.ErrRefused, "nothing is said of the key without the secret")
		assert.True(t, p.Pending())
		_, err = p.Pair(t.Context(), &hubloov1.PairRequest{CodeId: code.GetCodeId(), PublicKey: garbage, Proof: proof}, transport.Peer{})

		require.ErrorIs(t, err, pairing.ErrInvalidArgument)
		assert.False(t, p.Pending(), "a valid proof consumes the code")
	})

	t.Run("pairs only the key a certifying transport certified", func(t *testing.T) {
		p := open(t, NewEnv(t))
		person, other := NewPerson(t), NewPerson(t)
		created := create(t, p, "antoine")

		for _, peer := range []transport.Peer{
			{Certified: true},
			{Certified: true, Key: other.PublicKey},
			{Certified: true, Key: []byte("not a key")},
		} {
			_, err := p.Pair(t.Context(), request(t, created, person), peer)

			require.ErrorIs(t, err, pairing.ErrRefused)
		}
		assert.True(t, p.Pending(), "a certificate refused burns nothing")
		pair(t, p, created, person, transport.Peer{Certified: true, Key: person.PublicKey})
	})

	t.Run("pairs a code once when clients race", func(t *testing.T) {
		env := NewEnv(t)
		p := open(t, env)
		created := create(t, p, "antoine")
		const clients = 8
		errs := make([]error, clients)
		var wg sync.WaitGroup
		for i := range clients {
			req := request(t, created, NewPerson(t))
			wg.Go(func() { _, errs[i] = p.Pair(t.Context(), req, transport.Peer{}) })
		}
		wg.Wait()

		paired := 0
		for _, err := range errs {
			if err == nil {
				paired++
				continue
			}
			require.ErrorIs(t, err, pairing.ErrRefused)
		}
		assert.Equal(t, 1, paired)
	})

	t.Run("keeps each code apart", func(t *testing.T) {
		p := open(t, NewEnv(t))
		first, second := create(t, p, "antoine"), create(t, p, "leo")

		require.NoError(t, p.Cancel(t.Context(), first.GetPairing().GetCodeId()))

		assert.True(t, p.Pending())
		assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_PENDING, state(t, p, second))
		pair(t, p, second, NewPerson(t), transport.Peer{})
	})
}

func newUser(name string) *hubloov1.CreatePairingRequest {
	return &hubloov1.CreatePairingRequest{Target: &hubloov1.CreatePairingRequest_NewUserName{NewUserName: name}}
}

func existingUser(name string) *hubloov1.CreatePairingRequest {
	return &hubloov1.CreatePairingRequest{Target: &hubloov1.CreatePairingRequest_ExistingUserName{ExistingUserName: name}}
}

// createUnnamed makes a code for a new person the pairing names.
func createUnnamed(t *testing.T, p pairing.Pairing) *hubloov1.CreatePairingResponse {
	t.Helper()
	created, err := p.Create(t.Context(), &hubloov1.CreatePairingRequest{})
	require.NoError(t, err)
	return created
}

func create(t *testing.T, p pairing.Pairing, name string) *hubloov1.CreatePairingResponse {
	t.Helper()
	created, err := p.Create(t.Context(), newUser(name))
	require.NoError(t, err)
	return created
}

// request returns the request of the app that pairs person with the code created, proof included.
func request(t *testing.T, created *hubloov1.CreatePairingResponse, person Person) *hubloov1.PairRequest {
	t.Helper()
	code, err := pairing.DecodeCode(created.GetCode())
	require.NoError(t, err)
	return &hubloov1.PairRequest{
		CodeId:     code.GetCodeId(),
		PublicKey:  person.PublicKey,
		DeviceName: "MacBook of Antoine",
		Proof:      pairing.Proof(code.GetSecret(), code.GetCodeId(), code.GetServerKeyId(), person.KeyID),
	}
}

func pair(t *testing.T, p pairing.Pairing, created *hubloov1.CreatePairingResponse, person Person, peer transport.Peer) *hubloov1.PairResponse {
	t.Helper()
	paired, err := p.Pair(t.Context(), request(t, created, person), peer)
	require.NoError(t, err)
	return paired
}

func state(t *testing.T, p pairing.Pairing, created *hubloov1.CreatePairingResponse) hubloov1.PairingState {
	t.Helper()
	got, err := p.Get(t.Context(), created.GetPairing().GetCodeId())
	require.NoError(t, err)
	return got.GetState()
}
