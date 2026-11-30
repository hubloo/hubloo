package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"sync"

	"github.com/rs/zerolog"
	"go.uber.org/fx"
	"google.golang.org/protobuf/proto"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
)

// BackfillPaths keeps the files touched by the items of the sessions stored before their paths
// were kept, which the schema lists as pending, and returns how many sessions it went through. It
// reads and decodes the items of a session outside any transaction, then writes its paths in a
// short one, so the writes of the service never wait for a long session; a session cleared in
// between is no longer pending and gets nothing. It stops at the first failure or when ctx is
// done; what it has not done stays pending.
func BackfillPaths(ctx context.Context, db *sql.DB) (int, error) {
	done := 0
	for {
		if err := ctx.Err(); err != nil {
			return done, fmt.Errorf("backfill the paths: %w", err)
		}
		var sessionID, userID string
		err := db.QueryRowContext(ctx, "SELECT session_id, user_id FROM session_paths_pending LIMIT 1").
			Scan(&sessionID, &userID)
		if errors.Is(err, sql.ErrNoRows) {
			return done, nil
		}
		if err != nil {
			return done, fmt.Errorf("find a session to backfill: %w", err)
		}
		paths, err := touchedPaths(ctx, db, userID, sessionID)
		if err != nil {
			return done, err
		}
		if err := database.InTx(ctx, db, func(tx database.Conn) error {
			return keepPaths(ctx, tx, userID, sessionID, paths)
		}); err != nil {
			return done, err
		}
		done++
	}
}

// touchedPaths reads the files the items of a session touched, each once.
func touchedPaths(ctx context.Context, db *sql.DB, userID, sessionID string) ([]string, error) {
	rows, err := db.QueryContext(ctx, "SELECT content FROM items WHERE session_id = ? AND user_id = ?", sessionID, userID)
	if err != nil {
		return nil, fmt.Errorf("read the items to backfill: %w", err)
	}
	defer func() { _ = rows.Close() }()
	seen := map[string]bool{}
	var paths []string
	for rows.Next() {
		var content []byte
		if err := rows.Scan(&content); err != nil {
			return nil, fmt.Errorf("read an item to backfill: %w", err)
		}
		it := &hubloov1.Item{}
		// An item that no longer decodes has no path to give; the others still do.
		if proto.Unmarshal(content, it) != nil {
			continue
		}
		if path := item.TouchedPath(it); path != "" && !seen[path] {
			seen[path] = true
			paths = append(paths, path)
		}
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("read the items to backfill: %w", err)
	}
	return paths, nil
}

// keepPaths takes a session off the pending list and, when it was still on it, keeps its paths.
func keepPaths(ctx context.Context, tx database.Conn, userID, sessionID string, paths []string) error {
	result, err := tx.ExecContext(ctx, "DELETE FROM session_paths_pending WHERE session_id = ? AND user_id = ?",
		sessionID, userID)
	if err != nil {
		return fmt.Errorf("take the session off the backfill: %w", err)
	}
	removed, err := result.RowsAffected()
	if err != nil {
		return fmt.Errorf("take the session off the backfill: %w", err)
	}
	if removed == 0 {
		// Cleared since it was read: its paths went with its items.
		return nil
	}
	for _, path := range paths {
		if err := addPath(ctx, tx, userID, sessionID, path); err != nil {
			return err
		}
	}
	return nil
}

// backfillInBackground runs BackfillPaths once the service has started, behind the requests,
// and stops it when the service stops, before the database closes.
func backfillInBackground(lc fx.Lifecycle, db *sql.DB, log zerolog.Logger) {
	ctx, cancel := context.WithCancel(context.Background())
	var wg sync.WaitGroup
	lc.Append(fx.Hook{
		OnStart: func(context.Context) error {
			wg.Go(func() {
				done, err := BackfillPaths(ctx, db)
				switch {
				case err != nil && ctx.Err() == nil:
					log.Error().Err(err).Int("sessions", done).Msg("backfill of the touched paths failed")
				case done > 0:
					log.Info().Int("sessions", done).Msg("touched paths backfilled")
				}
			})
			return nil
		},
		OnStop: func(context.Context) error {
			cancel()
			wg.Wait()
			return nil
		},
	})
}
