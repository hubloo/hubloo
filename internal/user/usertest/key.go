package usertest

import (
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/id"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// KeyRepositories are the repositories the contract of the keys runs against, sharing one store.
type KeyRepositories struct {
	Users user.UserRepository
	Keys  user.KeyRepository
}

// unknownUser is the identifier of a user no repository holds.
const unknownUser = "usr_01jzzzzzzzzzzzzzzzzzzzzzzz"

// RunKeys runs the contract of the keys against the repositories open returns, each set new and
// empty.
func RunKeys(t *testing.T, open func(t *testing.T) KeyRepositories) {
	t.Helper()

	t.Run("refuses a key for a user removed", func(t *testing.T) {
		repos := open(t)
		person := removable(t, repos.Users)
		require.NoError(t, repos.Users.Remove(t.Context(), person))

		_, err := repos.Keys.Add(t.Context(), person, newPublicKey(t))

		require.ErrorIs(t, err, user.ErrNotFound)
	})

	t.Run("forgets the keys of a user removed, which may pair again", func(t *testing.T) {
		repos := open(t)
		person := removable(t, repos.Users)
		key := addKey(t, repos, person)
		revoked := addKey(t, repos, person)
		require.NoError(t, repos.Keys.Revoke(t.Context(), person, revoked.ID))

		require.NoError(t, repos.Users.Remove(t.Context(), person))

		_, err := repos.Keys.Find(t.Context(), key.ID)
		require.ErrorIs(t, err, user.ErrKeyNotFound)
		listed, err := repos.Keys.List(t.Context(), person)
		require.NoError(t, err)
		assert.Empty(t, listed)
		require.ErrorIs(t, repos.Keys.Touch(t.Context(), key.ID, time.Now()), user.ErrKeyNotFound)
		other := newUser(t, repos)
		_, err = repos.Keys.Add(t.Context(), other, key.PublicKey)
		require.NoError(t, err, "a key of a user removed pairs again")
		_, err = repos.Keys.Add(t.Context(), other, revoked.PublicKey)
		require.NoError(t, err, "a key revoked by a user removed pairs again")
	})

	t.Run("registers a key and finds it", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		public := newPublicKey(t)

		added, err := repos.Keys.Add(t.Context(), owner, public)
		require.NoError(t, err)
		found, err := repos.Keys.Find(t.Context(), added.ID)
		require.NoError(t, err)

		keyID, err := p256.KeyID(public)
		require.NoError(t, err)
		assert.Equal(t, keyID, added.ID)
		assert.Equal(t, owner, added.UserID)
		assert.Equal(t, public, added.PublicKey)
		assert.WithinDuration(t, time.Now(), added.CreateTime, time.Minute)
		assert.True(t, added.LastUsedTime.IsZero())
		assert.Equal(t, added, found)
	})

	t.Run("returns a key the user holds already as it is", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		added := addKey(t, repos, owner)
		require.NoError(t, repos.Keys.Touch(t.Context(), added.ID, time.Now()))
		held, err := repos.Keys.Find(t.Context(), added.ID)
		require.NoError(t, err)

		again, err := repos.Keys.Add(t.Context(), owner, added.PublicKey)

		require.NoError(t, err)
		assert.Equal(t, held, again)
		listed, err := repos.Keys.List(t.Context(), owner)
		require.NoError(t, err)
		assert.Equal(t, []*user.Key{held}, listed)
	})

	t.Run("refuses a key another user holds", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		other := newUser(t, repos)
		added := addKey(t, repos, owner)

		_, err := repos.Keys.Add(t.Context(), other, added.PublicKey)

		require.ErrorIs(t, err, user.ErrKeyExists)
		listed, err := repos.Keys.List(t.Context(), other)
		require.NoError(t, err)
		assert.Empty(t, listed)
		found, err := repos.Keys.Find(t.Context(), added.ID)
		require.NoError(t, err)
		assert.Equal(t, owner, found.UserID)
	})

	t.Run("registers a key once when callers race", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		public := newPublicKey(t)
		const callers = 8
		added := make([]*user.Key, callers)
		errs := make([]error, callers)
		var wg sync.WaitGroup
		for i := range callers {
			wg.Go(func() { added[i], errs[i] = repos.Keys.Add(t.Context(), owner, public) })
		}
		wg.Wait()

		for i := range callers {
			require.NoError(t, errs[i])
			assert.Equal(t, added[0], added[i])
		}
		listed, err := repos.Keys.List(t.Context(), owner)
		require.NoError(t, err)
		assert.Len(t, listed, 1)
	})

	t.Run("never registers a revoked key again", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		other := newUser(t, repos)
		revoked := addKey(t, repos, owner)
		addKey(t, repos, owner)
		require.NoError(t, repos.Keys.Revoke(t.Context(), owner, revoked.ID))

		_, again := repos.Keys.Add(t.Context(), owner, revoked.PublicKey)
		_, elsewhere := repos.Keys.Add(t.Context(), other, revoked.PublicKey)

		require.ErrorIs(t, again, user.ErrKeyExists)
		require.ErrorIs(t, elsewhere, user.ErrKeyExists)
	})

	t.Run("refuses a key for an unknown user", func(t *testing.T) {
		repos, _ := setUpKeys(t, open)

		_, err := repos.Keys.Add(t.Context(), unknownUser, newPublicKey(t))

		require.ErrorIs(t, err, user.ErrNotFound)
	})

	t.Run("registers P-256 public keys only", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		p384, err := ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
		require.NoError(t, err)
		ed, _, err := ed25519.GenerateKey(rand.Reader)
		require.NoError(t, err)

		for name, public := range map[string][]byte{
			"P-384": marshal(t, &p384.PublicKey), "Ed25519": marshal(t, ed),
		} {
			_, err := repos.Keys.Add(t.Context(), owner, public)
			require.ErrorIs(t, err, p256.ErrNotP256, name)
		}
		for _, public := range [][]byte{nil, []byte("not a key"), newPublicKey(t)[:40]} {
			_, err := repos.Keys.Add(t.Context(), owner, public)
			require.Error(t, err)
		}
		listed, err := repos.Keys.List(t.Context(), owner)
		require.NoError(t, err)
		assert.Empty(t, listed)
	})

	t.Run("refuses another encoding of a key held or revoked", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		other := newUser(t, repos)
		held := addKey(t, repos, owner)
		revoked := addKey(t, repos, owner)
		require.NoError(t, repos.Keys.Revoke(t.Context(), owner, revoked.ID))

		for _, key := range []*user.Key{held, revoked} {
			for _, userID := range []string{owner, other} {
				_, err := repos.Keys.Add(t.Context(), userID, reencoded(key.PublicKey))
				require.ErrorIs(t, err, p256.ErrNotCanonical)
			}
		}
		listed, err := repos.Keys.List(t.Context(), other)
		require.NoError(t, err)
		assert.Empty(t, listed)
		mine, err := repos.Keys.List(t.Context(), owner)
		require.NoError(t, err)
		assert.Equal(t, []*user.Key{held}, mine)
	})

	t.Run("does not find an unknown key", func(t *testing.T) {
		repos, _ := setUpKeys(t, open)

		_, err := repos.Keys.Find(t.Context(), keyID(t, newPublicKey(t)))

		require.ErrorIs(t, err, user.ErrKeyNotFound)
	})

	t.Run("does not find a revoked key", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		revoked := addKey(t, repos, owner)
		addKey(t, repos, owner)
		require.NoError(t, repos.Keys.Revoke(t.Context(), owner, revoked.ID))

		_, err := repos.Keys.Find(t.Context(), revoked.ID)

		require.ErrorIs(t, err, user.ErrKeyNotFound)
	})

	t.Run("lists the keys of the user, the first registered first", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		other := newUser(t, repos)
		first := addKey(t, repos, owner)
		revoked := addKey(t, repos, owner)
		theirs := addKey(t, repos, other)
		third := addKey(t, repos, owner)
		require.NoError(t, repos.Keys.Revoke(t.Context(), owner, revoked.ID))

		mine, err := repos.Keys.List(t.Context(), owner)
		require.NoError(t, err)
		others, err := repos.Keys.List(t.Context(), other)
		require.NoError(t, err)
		nobody, err := repos.Keys.List(t.Context(), unknownUser)
		require.NoError(t, err)

		assert.Equal(t, []*user.Key{first, third}, mine)
		assert.Equal(t, []*user.Key{theirs}, others)
		assert.Empty(t, nobody)
	})

	t.Run("revokes a key of the user only", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		other := newUser(t, repos)
		mine := addKey(t, repos, owner)
		addKey(t, repos, owner)
		addKey(t, repos, other)
		addKey(t, repos, other)

		require.ErrorIs(t, repos.Keys.Revoke(t.Context(), other, mine.ID), user.ErrKeyNotFound)
		require.ErrorIs(t, repos.Keys.Revoke(t.Context(), owner, keyID(t, newPublicKey(t))), user.ErrKeyNotFound)
		_, err := repos.Keys.Find(t.Context(), mine.ID)
		require.NoError(t, err)

		require.NoError(t, repos.Keys.Revoke(t.Context(), owner, mine.ID))
		require.ErrorIs(t, repos.Keys.Revoke(t.Context(), owner, mine.ID), user.ErrKeyNotFound)
	})

	t.Run("never revokes the last key of the user", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		first := addKey(t, repos, owner)
		second := addKey(t, repos, owner)

		require.NoError(t, repos.Keys.Revoke(t.Context(), owner, first.ID))
		require.ErrorIs(t, repos.Keys.Revoke(t.Context(), owner, second.ID), user.ErrLastKey)

		found, err := repos.Keys.Find(t.Context(), second.ID)
		require.NoError(t, err)
		assert.Equal(t, second, found)
	})

	t.Run("keeps a key when the last two are revoked at once", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		keys := []*user.Key{addKey(t, repos, owner), addKey(t, repos, owner)}
		errs := make([]error, len(keys))
		var wg sync.WaitGroup
		for i, key := range keys {
			wg.Go(func() { errs[i] = repos.Keys.Revoke(t.Context(), owner, key.ID) })
		}
		wg.Wait()

		revoked := 0
		for _, err := range errs {
			if err == nil {
				revoked++
				continue
			}
			require.ErrorIs(t, err, user.ErrLastKey)
		}
		assert.Equal(t, 1, revoked)
		listed, err := repos.Keys.List(t.Context(), owner)
		require.NoError(t, err)
		assert.Len(t, listed, 1)
	})

	t.Run("revokes every key of the user", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		other := newUser(t, repos)
		first := addKey(t, repos, owner)
		second := addKey(t, repos, owner)
		theirs := addKey(t, repos, other)

		require.NoError(t, repos.Keys.RevokeAll(t.Context(), owner))
		require.NoError(t, repos.Keys.RevokeAll(t.Context(), unknownUser))

		for _, key := range []*user.Key{first, second} {
			_, err := repos.Keys.Find(t.Context(), key.ID)
			require.ErrorIs(t, err, user.ErrKeyNotFound)
			_, err = repos.Keys.Add(t.Context(), owner, key.PublicKey)
			require.ErrorIs(t, err, user.ErrKeyExists)
		}
		listed, err := repos.Keys.List(t.Context(), owner)
		require.NoError(t, err)
		assert.Empty(t, listed)
		found, err := repos.Keys.Find(t.Context(), theirs.ID)
		require.NoError(t, err)
		assert.Equal(t, theirs, found)
	})

	t.Run("forgets every key of the user, revoked ones included", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		other := newUser(t, repos)
		held := addKey(t, repos, owner)
		revoked := addKey(t, repos, owner)
		require.NoError(t, repos.Keys.Revoke(t.Context(), owner, revoked.ID))
		theirs := addKey(t, repos, other)

		require.NoError(t, repos.Keys.DeleteAll(t.Context(), owner))
		require.NoError(t, repos.Keys.DeleteAll(t.Context(), unknownUser))

		_, err := repos.Keys.Find(t.Context(), held.ID)
		require.ErrorIs(t, err, user.ErrKeyNotFound)
		listed, err := repos.Keys.List(t.Context(), owner)
		require.NoError(t, err)
		assert.Empty(t, listed)
		found, err := repos.Keys.Find(t.Context(), theirs.ID)
		require.NoError(t, err)
		assert.Equal(t, theirs, found)
		for _, key := range []*user.Key{held, revoked} {
			again, err := repos.Keys.Add(t.Context(), other, key.PublicKey)
			require.NoError(t, err, "a key forgotten may be registered again")
			assert.Equal(t, other, again.UserID)
		}
	})

	t.Run("records the last use of a key, never moving it back", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		key := addKey(t, repos, owner)
		at := time.Date(2026, 12, 3, 12, 0, 0, 123456789, time.UTC)

		require.NoError(t, repos.Keys.Touch(t.Context(), key.ID, at))
		require.NoError(t, repos.Keys.Touch(t.Context(), key.ID, at.Add(-time.Hour)))

		found, err := repos.Keys.Find(t.Context(), key.ID)
		require.NoError(t, err)
		assert.True(t, at.Equal(found.LastUsedTime), found.LastUsedTime)
		listed, err := repos.Keys.List(t.Context(), owner)
		require.NoError(t, err)
		require.Len(t, listed, 1)
		assert.True(t, at.Equal(listed[0].LastUsedTime), listed[0].LastUsedTime)
	})

	t.Run("records no use of a key unknown or revoked", func(t *testing.T) {
		repos, owner := setUpKeys(t, open)
		revoked := addKey(t, repos, owner)
		addKey(t, repos, owner)
		require.NoError(t, repos.Keys.Revoke(t.Context(), owner, revoked.ID))

		require.ErrorIs(t, repos.Keys.Touch(t.Context(), revoked.ID, time.Now()), user.ErrKeyNotFound)
		require.ErrorIs(t, repos.Keys.Touch(t.Context(), keyID(t, newPublicKey(t)), time.Now()), user.ErrKeyNotFound)
	})
}

// removable creates the default user, then a user who may be removed, and returns the latter.
func removable(t *testing.T, users user.UserRepository) string {
	t.Helper()
	_, err := users.EnsureDefault(t.Context())
	require.NoError(t, err)
	created, err := users.Create(t.Context(), "removable")
	require.NoError(t, err)
	return created.ID
}

// setUpKeys opens the repositories and creates a user owning the keys of the test.
func setUpKeys(t *testing.T, open func(t *testing.T) KeyRepositories) (KeyRepositories, string) {
	t.Helper()
	repos := open(t)
	return repos, newUser(t, repos)
}

// newUser creates a user of a name of its own: no two users go by the same name.
func newUser(t *testing.T, repos KeyRepositories) string {
	t.Helper()
	name, err := id.New("someone")
	require.NoError(t, err)
	created, err := repos.Users.Create(t.Context(), name)
	require.NoError(t, err)
	return created.ID
}

// addKey registers a new key for the user.
func addKey(t *testing.T, repos KeyRepositories, userID string) *user.Key {
	t.Helper()
	added, err := repos.Keys.Add(t.Context(), userID, newPublicKey(t))
	require.NoError(t, err)
	return added
}

// newPublicKey returns the DER of the SubjectPublicKeyInfo of a new P-256 key.
func newPublicKey(t *testing.T) []byte {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	return marshal(t, &key.PublicKey)
}

func marshal(t *testing.T, public any) []byte {
	t.Helper()
	der, err := x509.MarshalPKIXPublicKey(public)
	require.NoError(t, err)
	return der
}

// reencoded returns der, the DER of a SubjectPublicKeyInfo of a P-256 key, in another encoding the
// parsers of ASN.1 still read: a NULL appended inside its outer SEQUENCE, whose 0x59 bytes become
// 0x5b.
func reencoded(der []byte) []byte {
	out := append([]byte{0x30, 0x5b}, der[2:]...)
	return append(out, 0x05, 0x00)
}

func keyID(t *testing.T, public []byte) string {
	t.Helper()
	id, err := p256.KeyID(public)
	require.NoError(t, err)
	return id
}
