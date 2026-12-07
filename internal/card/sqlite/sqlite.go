// Package sqlite keeps the index of the cards and their assets in the SQLite database of the
// service.
package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/card"
	database "github.com/hubloo/hubloo/internal/database/sqlite"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
)

// Module provides the card.Repository of the database.
var Module = fx.Module("card.sqlite", fx.Provide(New))

type repository struct {
	conn database.Conn
	// inTx is set for the repository of a unit of work.
	inTx bool
}

// New returns the card.Repository stored in db.
func New(db *sql.DB) card.Repository {
	return &repository{conn: db}
}

// NewTx returns the card.Repository whose reads and writes belong to tx.
func NewTx(tx *sql.Tx) card.Repository {
	return &repository{conn: tx, inTx: true}
}

const columns = "session_id, card_id, key, item_id, state"

func (r *repository) Put(ctx context.Context, userID string, rec card.Record) error {
	if err := r.outside(ctx); err != nil {
		return err
	}
	_, err := r.conn.ExecContext(ctx, `INSERT INTO cards (user_id, `+columns+`) VALUES (?, ?, ?, ?, ?, ?)
		ON CONFLICT (session_id, card_id) DO UPDATE SET key = excluded.key, item_id = excluded.item_id, state = excluded.state
		WHERE cards.user_id = excluded.user_id`,
		userID, rec.SessionID, rec.CardID, rec.Key, rec.ItemID, int32(rec.State))
	if database.IsForeignKeyViolation(err) {
		return fmt.Errorf("user %s: %w", userID, user.ErrNotFound)
	}
	if err != nil {
		return fmt.Errorf("keep the card: %w", err)
	}
	return nil
}

func (r *repository) Get(ctx context.Context, userID, sessionID, cardID string) (card.Record, error) {
	return r.one(ctx, "WHERE user_id = ? AND session_id = ? AND card_id = ?", userID, sessionID, cardID)
}

func (r *repository) ByKey(ctx context.Context, userID, sessionID, key string) (card.Record, error) {
	if key == "" {
		if err := r.outside(ctx); err != nil {
			return card.Record{}, err
		}
		return card.Record{}, card.ErrCardNotFound
	}
	return r.one(ctx, "WHERE user_id = ? AND session_id = ? AND key = ?", userID, sessionID, key)
}

// one reads the card the condition selects.
func (r *repository) one(ctx context.Context, condition string, args ...any) (card.Record, error) {
	if err := r.outside(ctx); err != nil {
		return card.Record{}, err
	}
	var (
		rec   card.Record
		state int32
	)
	err := r.conn.QueryRowContext(ctx, "SELECT "+columns+" FROM cards "+condition, args...).
		Scan(&rec.SessionID, &rec.CardID, &rec.Key, &rec.ItemID, &state)
	if errors.Is(err, sql.ErrNoRows) {
		return card.Record{}, card.ErrCardNotFound
	}
	if err != nil {
		return card.Record{}, fmt.Errorf("read the card: %w", err)
	}
	rec.State = hubloov1.CardState(state)
	return rec, nil
}

func (r *repository) Waiting(ctx context.Context, userID, sessionID string) ([]card.Record, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	rows, err := r.conn.QueryContext(ctx, "SELECT "+columns+` FROM cards
		WHERE user_id = ? AND session_id = ? AND state = ? ORDER BY rid`,
		userID, sessionID, int32(hubloov1.CardState_CARD_STATE_WAITING))
	if err != nil {
		return nil, fmt.Errorf("list the waiting cards: %w", err)
	}
	defer func() { _ = rows.Close() }()
	var waiting []card.Record
	for rows.Next() {
		var (
			rec   card.Record
			state int32
		)
		if err := rows.Scan(&rec.SessionID, &rec.CardID, &rec.Key, &rec.ItemID, &state); err != nil {
			return nil, fmt.Errorf("list the waiting cards: %w", err)
		}
		rec.State = hubloov1.CardState(state)
		waiting = append(waiting, rec)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("list the waiting cards: %w", err)
	}
	return waiting, nil
}

func (r *repository) Copy(ctx context.Context, userID, fromSessionID, intoSessionID string, items map[string]string) error {
	if err := r.outside(ctx); err != nil {
		return err
	}
	err := database.InTx(ctx, r.conn, func(tx database.Conn) error {
		for from, into := range items {
			if _, err := tx.ExecContext(ctx, `INSERT INTO cards (user_id, `+columns+`)
				SELECT user_id, ?, card_id, key, ?, state FROM cards
				WHERE user_id = ? AND session_id = ? AND item_id = ?
				ON CONFLICT DO NOTHING`, intoSessionID, into, userID, fromSessionID, from); err != nil {
				return fmt.Errorf("copy the cards: %w", err)
			}
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO card_assets (user_id, session_id, asset_id, sha256, name, width, height)
			SELECT user_id, ?, asset_id, sha256, name, width, height FROM card_assets
			WHERE user_id = ? AND session_id = ?
			ON CONFLICT DO NOTHING`, intoSessionID, userID, fromSessionID); err != nil {
			return fmt.Errorf("copy the cards: %w", err)
		}
		return nil
	})
	if err != nil {
		return fmt.Errorf("copy the cards of session %s: %w", fromSessionID, err)
	}
	return nil
}

func (r *repository) PutAsset(ctx context.Context, userID, sessionID string, a card.Asset, data []byte) error {
	if err := r.outside(ctx); err != nil {
		return err
	}
	if data == nil {
		data = []byte{}
	}
	err := database.InTx(ctx, r.conn, func(tx database.Conn) error {
		if _, err := tx.ExecContext(ctx, `INSERT INTO card_blobs (user_id, sha256, media_type, size, data) VALUES (?, ?, ?, ?, ?)
			ON CONFLICT (user_id, sha256) DO NOTHING`, userID, a.SHA256, a.MediaType, a.Size, data); err != nil {
			return err //nolint:wrapcheck // wrapped below
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO card_assets (user_id, session_id, asset_id, sha256, name, width, height)
			VALUES (?, ?, ?, ?, ?, ?, ?)
			ON CONFLICT (session_id, asset_id) DO UPDATE SET sha256 = excluded.sha256, name = excluded.name,
				width = excluded.width, height = excluded.height
			WHERE card_assets.user_id = excluded.user_id`,
			userID, sessionID, a.ID, a.SHA256, a.Name, a.Width, a.Height)
		return err //nolint:wrapcheck // wrapped below
	})
	if database.IsForeignKeyViolation(err) {
		return fmt.Errorf("user %s: %w", userID, user.ErrNotFound)
	}
	if err != nil {
		return fmt.Errorf("keep the asset: %w", err)
	}
	return nil
}

func (r *repository) Asset(ctx context.Context, userID, sessionID, assetID string) (card.Asset, []byte, error) {
	if err := r.outside(ctx); err != nil {
		return card.Asset{}, nil, err
	}
	a := card.Asset{ID: assetID}
	var data []byte
	err := r.conn.QueryRowContext(ctx, `SELECT a.sha256, a.name, a.width, a.height, b.media_type, b.size, b.data
		FROM card_assets a JOIN card_blobs b ON b.user_id = a.user_id AND b.sha256 = a.sha256
		WHERE a.user_id = ? AND a.session_id = ? AND a.asset_id = ?`, userID, sessionID, assetID).
		Scan(&a.SHA256, &a.Name, &a.Width, &a.Height, &a.MediaType, &a.Size, &data)
	if errors.Is(err, sql.ErrNoRows) {
		return card.Asset{}, nil, card.ErrCardNotFound
	}
	if err != nil {
		return card.Asset{}, nil, fmt.Errorf("read the asset: %w", err)
	}
	return a, data, nil
}

func (r *repository) DeleteAssets(ctx context.Context, userID, sessionID string, assetIDs []string) error {
	if err := r.outside(ctx); err != nil {
		return err
	}
	err := database.InTx(ctx, r.conn, func(tx database.Conn) error {
		for _, assetID := range assetIDs {
			var sum string
			err := tx.QueryRowContext(ctx, `DELETE FROM card_assets WHERE user_id = ? AND session_id = ? AND asset_id = ?
				RETURNING sha256`, userID, sessionID, assetID).Scan(&sum)
			if errors.Is(err, sql.ErrNoRows) {
				continue
			}
			if err != nil {
				return err //nolint:wrapcheck // wrapped below
			}
			if _, err := tx.ExecContext(ctx, `DELETE FROM card_blobs WHERE user_id = ? AND sha256 = ?
				AND NOT EXISTS (SELECT 1 FROM card_assets a WHERE a.user_id = card_blobs.user_id AND a.sha256 = card_blobs.sha256)`,
				userID, sum); err != nil {
				return err //nolint:wrapcheck // wrapped below
			}
		}
		return nil
	})
	if err != nil {
		return fmt.Errorf("delete the assets: %w", err)
	}
	return nil
}

func (r *repository) AssetBytes(ctx context.Context, userID, sessionID string) (int64, error) {
	if err := r.outside(ctx); err != nil {
		return 0, err
	}
	var total int64
	err := r.conn.QueryRowContext(ctx, `SELECT COALESCE(SUM(b.size), 0)
		FROM card_assets a JOIN card_blobs b ON b.user_id = a.user_id AND b.sha256 = a.sha256
		WHERE a.user_id = ? AND a.session_id = ?`, userID, sessionID).Scan(&total)
	if err != nil {
		return 0, fmt.Errorf("count the bytes of the assets: %w", err)
	}
	return total, nil
}

// outside refuses the context of a unit of work in a repository outside it.
func (r *repository) outside(ctx context.Context) error {
	if r.inTx {
		return nil
	}
	return store.Outside(ctx) //nolint:wrapcheck // the sentinel of the store
}
