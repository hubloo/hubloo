package sqlite_test

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/internal/user/sqlite"
	"github.com/hubloo/hubloo/internal/user/usertest"
)

func TestKeysContract(t *testing.T) {
	usertest.RunKeys(t, func(t *testing.T) usertest.KeyRepositories {
		db := sqlitetest.Open(t)
		return usertest.KeyRepositories{Users: sqlite.New(db), Keys: sqlite.NewKeyRepository(db)}
	})
}

func TestRemovalContract(t *testing.T) {
	usertest.RunRemoval(t, func(t *testing.T) usertest.Repositories {
		db := sqlitetest.Open(t)
		return usertest.Repositories{Users: sqlite.New(db), Sessions: sessionsqlite.New(db)}
	})
}

func publicKey(t *testing.T) []byte {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	der, err := x509.MarshalPKIXPublicKey(&key.PublicKey)
	require.NoError(t, err)
	return der
}

func TestTheKeysRefuseTheContextOfAUnitOfWork(t *testing.T) {
	keys := sqlite.NewKeyRepository(sqlitetest.Open(t))
	ctx := store.ContextInTx(t.Context())

	_, err := keys.Add(ctx, "usr_1", publicKey(t))
	require.ErrorIs(t, err, store.ErrNested)
	_, err = keys.Find(ctx, "key")
	require.ErrorIs(t, err, store.ErrNested)
	_, err = keys.List(ctx, "usr_1")
	require.ErrorIs(t, err, store.ErrNested)
	require.ErrorIs(t, keys.Revoke(ctx, "usr_1", "key"), store.ErrNested)
	require.ErrorIs(t, keys.RevokeAll(ctx, "usr_1"), store.ErrNested)
	require.ErrorIs(t, keys.DeleteAll(ctx, "usr_1"), store.ErrNested)
	require.ErrorIs(t, keys.Touch(ctx, "key", time.Now()), store.ErrNested)
}

func TestFailuresOfTheDatabaseAreReturnedByTheKeys(t *testing.T) {
	db := sqlitetest.Open(t)
	keys := sqlite.NewKeyRepository(db)
	require.NoError(t, db.Close())

	_, err := keys.Add(t.Context(), "usr_1", publicKey(t))
	require.ErrorContains(t, err, "register a key")
	_, err = keys.Find(t.Context(), "key")
	require.ErrorContains(t, err, "read a key")
	_, err = keys.List(t.Context(), "usr_1")
	require.ErrorContains(t, err, "list the keys")
	require.ErrorContains(t, keys.Revoke(t.Context(), "usr_1", "key"), "revoke a key")
	require.ErrorContains(t, keys.RevokeAll(t.Context(), "usr_1"), "revoke the keys")
	require.ErrorContains(t, keys.DeleteAll(t.Context(), "usr_1"), "forget the keys")
	require.ErrorContains(t, keys.Touch(t.Context(), "key", time.Now()), "touch a key")
}

func TestListFailsOnACorruptKey(t *testing.T) {
	db := sqlitetest.Open(t)
	users := sqlite.New(db)
	owner, err := users.Create(t.Context(), "a")
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "DROP TABLE user_keys; CREATE TABLE user_keys "+
		"(id TEXT, user_id TEXT, public_key BLOB, created_at TEXT, last_used_at INTEGER, revoked_at INTEGER)")
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "INSERT INTO user_keys VALUES ('key', ?, x'00', 'soon', 0, 0)", owner.ID)
	require.NoError(t, err)

	_, err = sqlite.NewKeyRepository(db).List(t.Context(), owner.ID)

	require.ErrorContains(t, err, "read a key")
}

func TestAUserDeletedTakesTheirKeysAlong(t *testing.T) {
	db := sqlitetest.Open(t)
	users := sqlite.New(db)
	keys := sqlite.NewKeyRepository(db)
	removed, err := users.Create(t.Context(), "removed")
	require.NoError(t, err)
	other, err := users.Create(t.Context(), "other")
	require.NoError(t, err)
	public := publicKey(t)
	held, err := keys.Add(t.Context(), removed.ID, public)
	require.NoError(t, err)
	revoked, err := keys.Add(t.Context(), removed.ID, publicKey(t))
	require.NoError(t, err)
	require.NoError(t, keys.Revoke(t.Context(), removed.ID, revoked.ID))

	_, err = db.ExecContext(t.Context(), "DELETE FROM users WHERE id = ?", removed.ID)
	require.NoError(t, err)

	var left int
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT COUNT(*) FROM user_keys").Scan(&left))
	assert.Zero(t, left)
	again, err := keys.Add(t.Context(), other.ID, public)
	require.NoError(t, err, "the same key pairs again")
	assert.Equal(t, held.ID, again.ID)
}

func TestModuleProvidesTheKeys(t *testing.T) {
	var keys user.KeyRepository
	fxtest.New(t, fx.Supply(sqlitetest.Open(t)), sqlite.Module, fx.Populate(&keys)).RequireStart().RequireStop()

	assert.NotNil(t, keys)
}
