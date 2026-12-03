package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/p256"
)

// held is the condition of the keys of the users not removed: a key of a user removed is never
// found, listed nor used, even before it is deleted with them.
const held = `user_id IN (SELECT id FROM users WHERE deleted = 0)`

type keyRepository struct {
	db *sql.DB
}

// NewKeyRepository returns the KeyRepository stored in db.
func NewKeyRepository(db *sql.DB) user.KeyRepository {
	return &keyRepository{db: db}
}

// Add relies on the primary key for a key registered already, revoked or not, and inserts only for
// a user who exists and is not removed: one statement, so two callers adding the same key cannot
// both register it, and a key added while its user is removed is either refused or deleted with
// the user (users.Remove).
func (r *keyRepository) Add(ctx context.Context, userID string, publicKey []byte) (*user.Key, error) {
	if err := store.Outside(ctx); err != nil {
		return nil, err //nolint:wrapcheck // the sentinel of the store
	}
	keyID, err := p256.KeyID(publicKey)
	if err != nil {
		return nil, fmt.Errorf("register a key: %w", err)
	}
	added := &user.Key{
		ID: keyID, UserID: userID, PublicKey: append([]byte(nil), publicKey...), CreateTime: time.Now().UTC(),
	}
	result, err := r.db.ExecContext(ctx, `INSERT INTO user_keys (id, user_id, public_key, created_at, last_used_at, revoked_at)
		SELECT ?, ?, ?, ?, 0, 0 WHERE EXISTS (SELECT 1 FROM users WHERE id = ? AND deleted = 0)`,
		added.ID, added.UserID, added.PublicKey, added.CreateTime.UnixNano(), userID)
	switch {
	case database.IsUniqueViolation(err):
		return r.held(ctx, userID, keyID)
	case err != nil:
		return nil, fmt.Errorf("register a key: %w", err)
	}
	inserted, err := result.RowsAffected()
	if err != nil {
		return nil, fmt.Errorf("register a key: %w", err)
	}
	if inserted == 0 {
		return nil, fmt.Errorf("user %s: %w", userID, user.ErrNotFound)
	}
	return added, nil
}

// held returns the key keyID, registered already, when the user holds it and it is not revoked, and
// ErrKeyExists otherwise.
func (r *keyRepository) held(ctx context.Context, userID, keyID string) (*user.Key, error) {
	found, err := scanKey(r.db.QueryRowContext(ctx, `SELECT id, user_id, public_key, created_at, last_used_at
		FROM user_keys WHERE id = ? AND user_id = ? AND revoked_at = 0`, keyID, userID).Scan)
	if errors.Is(err, user.ErrKeyNotFound) {
		return nil, user.ErrKeyExists
	}
	return found, err
}

func (r *keyRepository) Find(ctx context.Context, keyID string) (*user.Key, error) {
	if err := store.Outside(ctx); err != nil {
		return nil, err //nolint:wrapcheck // the sentinel of the store
	}
	return scanKey(r.db.QueryRowContext(ctx, `SELECT id, user_id, public_key, created_at, last_used_at
		FROM user_keys WHERE id = ? AND revoked_at = 0 AND `+held, keyID).Scan)
}

func (r *keyRepository) List(ctx context.Context, userID string) ([]*user.Key, error) {
	if err := store.Outside(ctx); err != nil {
		return nil, err //nolint:wrapcheck // the sentinel of the store
	}
	rows, err := r.db.QueryContext(ctx, `SELECT id, user_id, public_key, created_at, last_used_at
		FROM user_keys WHERE user_id = ? AND revoked_at = 0 AND `+held+` ORDER BY created_at, rowid`, userID)
	if err != nil {
		return nil, fmt.Errorf("list the keys: %w", err)
	}
	defer func() { _ = rows.Close() }()
	var keys []*user.Key
	for rows.Next() {
		found, err := scanKey(rows.Scan)
		if err != nil {
			return nil, err
		}
		keys = append(keys, found)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("list the keys: %w", err)
	}
	return keys, nil
}

// Revoke counts the keys of the user in the statement that revokes, so that two revocations at
// once can never leave the user without a key.
func (r *keyRepository) Revoke(ctx context.Context, userID, keyID string) error {
	if err := store.Outside(ctx); err != nil {
		return err //nolint:wrapcheck // the sentinel of the store
	}
	result, err := r.db.ExecContext(ctx, `UPDATE user_keys SET revoked_at = ?
		WHERE id = ? AND user_id = ? AND revoked_at = 0
		AND (SELECT COUNT(*) FROM user_keys WHERE user_id = ? AND revoked_at = 0) > 1`,
		time.Now().UTC().UnixNano(), keyID, userID, userID)
	if err != nil {
		return fmt.Errorf("revoke a key: %w", err)
	}
	revoked, err := result.RowsAffected()
	if err != nil {
		return fmt.Errorf("revoke a key: %w", err)
	}
	if revoked > 0 {
		return nil
	}
	// Nothing revoked: the user holds no such key, or it is their last.
	var held int
	err = r.db.QueryRowContext(ctx, "SELECT COUNT(*) FROM user_keys WHERE id = ? AND user_id = ? AND revoked_at = 0",
		keyID, userID).Scan(&held)
	switch {
	case err != nil:
		return fmt.Errorf("revoke a key: %w", err)
	case held == 0:
		return user.ErrKeyNotFound
	default:
		return user.ErrLastKey
	}
}

func (r *keyRepository) RevokeAll(ctx context.Context, userID string) error {
	if err := store.Outside(ctx); err != nil {
		return err //nolint:wrapcheck // the sentinel of the store
	}
	if _, err := r.db.ExecContext(ctx, "UPDATE user_keys SET revoked_at = ? WHERE user_id = ? AND revoked_at = 0",
		time.Now().UTC().UnixNano(), userID); err != nil {
		return fmt.Errorf("revoke the keys: %w", err)
	}
	return nil
}

func (r *keyRepository) DeleteAll(ctx context.Context, userID string) error {
	if err := store.Outside(ctx); err != nil {
		return err //nolint:wrapcheck // the sentinel of the store
	}
	if _, err := r.db.ExecContext(ctx, "DELETE FROM user_keys WHERE user_id = ?", userID); err != nil {
		return fmt.Errorf("forget the keys: %w", err)
	}
	return nil
}

// Touch never moves the last use back: the requests of a key may record their uses out of order.
func (r *keyRepository) Touch(ctx context.Context, keyID string, at time.Time) error {
	if err := store.Outside(ctx); err != nil {
		return err //nolint:wrapcheck // the sentinel of the store
	}
	result, err := r.db.ExecContext(ctx, `UPDATE user_keys SET last_used_at = MAX(last_used_at, ?)
		WHERE id = ? AND revoked_at = 0 AND `+held, at.UnixNano(), keyID)
	if err != nil {
		return fmt.Errorf("touch a key: %w", err)
	}
	touched, err := result.RowsAffected()
	if err != nil {
		return fmt.Errorf("touch a key: %w", err)
	}
	if touched == 0 {
		return user.ErrKeyNotFound
	}
	return nil
}

// scanKey reads a key through the Scan of a *sql.Row or a *sql.Rows.
func scanKey(row func(dest ...any) error) (*user.Key, error) {
	var (
		found            user.Key
		created, lastUse int64
	)
	err := row(&found.ID, &found.UserID, &found.PublicKey, &created, &lastUse)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, user.ErrKeyNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("read a key: %w", err)
	}
	found.CreateTime = time.Unix(0, created).UTC()
	if lastUse != 0 {
		found.LastUsedTime = time.Unix(0, lastUse).UTC()
	}
	return &found, nil
}
