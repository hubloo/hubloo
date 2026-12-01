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

const (
	// agentBatchRows and agentBatchBytes bound a batch of the backfill of the agents: the items it
	// reads before it writes, and the transaction that writes their agents, which rewrites each row.
	agentBatchRows  = 500
	agentBatchBytes = 4 << 20
)

// BackfillAgents keeps the agent of the items of the sessions stored before it was kept, which the
// schema lists as pending, and returns how many sessions it went through: those whose pages of
// one agent were read first, since they are read without the index meanwhile, then the most
// recently updated, the likeliest to be open. It reads and decodes the items of a
// session in batches outside any transaction, and writes the agents of each batch in a short one,
// so the writes of the service never wait long and its memory stays bounded whatever the size of
// a session; the agent of an item never changes, so a batch done again writes the same. A session
// leaves the pending list once all its items are read. It stops at the first failure or when ctx
// is done; what it has not done stays pending and is done again from its start.
func BackfillAgents(ctx context.Context, db *sql.DB) (int, error) {
	done := 0
	for {
		if err := ctx.Err(); err != nil {
			return done, fmt.Errorf("backfill the agents: %w", err)
		}
		sessionID, userID, err := nextAgentsPending(ctx, db)
		if errors.Is(err, sql.ErrNoRows) {
			return done, nil
		}
		if err != nil {
			return done, err
		}
		if err := backfillAgentsOf(ctx, db, userID, sessionID); err != nil {
			return done, err
		}
		done++
	}
}

// nextAgentsPending returns the session the backfill of the agents takes next, or sql.ErrNoRows.
func nextAgentsPending(ctx context.Context, db *sql.DB) (sessionID, userID string, err error) {
	err = db.QueryRowContext(ctx, `SELECT p.session_id, p.user_id FROM items_agent_pending p
		CROSS JOIN sessions s ON s.id = p.session_id ORDER BY p.read DESC, s.updated_at DESC, s.id LIMIT 1`).
		Scan(&sessionID, &userID)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return "", "", fmt.Errorf("find a session to backfill: %w", err)
	}
	return sessionID, userID, err //nolint:wrapcheck // sql.ErrNoRows says nothing is left
}

// backfillAgentsOf keeps the agents of the items of a session, batch after batch, then takes the
// session off the pending list.
func backfillAgentsOf(ctx context.Context, db *sql.DB, userID, sessionID string) error {
	var after int64
	for {
		agents, last, full, err := readAgents(ctx, db, userID, sessionID, after)
		if err != nil {
			return err
		}
		if err := database.InTx(ctx, db, func(tx database.Conn) error {
			for rid, agent := range agents {
				// The row of the rowid read, unless purged since: a rowid freed may be given again.
				if _, err := tx.ExecContext(ctx, "UPDATE items SET agent_id = ? WHERE rid = ? AND session_id = ? AND user_id = ?",
					agent, rid, sessionID, userID); err != nil {
					return fmt.Errorf("keep the agent of an item: %w", err)
				}
			}
			if full {
				return nil
			}
			if _, err := tx.ExecContext(ctx, "DELETE FROM items_agent_pending WHERE session_id = ? AND user_id = ?",
				sessionID, userID); err != nil {
				return fmt.Errorf("take the session off the backfill of the agents: %w", err)
			}
			return nil
		}); err != nil {
			return err
		}
		if !full {
			return nil
		}
		after = last
	}
}

// readAgents reads a batch of the items of a session after a position and returns the agents of
// those of a sub-agent by rowid, the position of the last one read, and whether the batch was
// full, more items possibly left.
func readAgents(ctx context.Context, db *sql.DB, userID, sessionID string, after int64) (map[int64]string, int64, bool, error) {
	rows, err := db.QueryContext(ctx, `SELECT rid, position, content FROM items
		WHERE session_id = ? AND user_id = ? AND position > ? ORDER BY position LIMIT ?`,
		sessionID, userID, after, agentBatchRows)
	if err != nil {
		return nil, 0, false, fmt.Errorf("read the items to backfill: %w", err)
	}
	defer func() { _ = rows.Close() }()
	agents := map[int64]string{}
	count, size := 0, 0
	for size < agentBatchBytes && rows.Next() {
		var rid int64
		var content []byte
		if err := rows.Scan(&rid, &after, &content); err != nil {
			return nil, 0, false, fmt.Errorf("read an item to backfill: %w", err)
		}
		count, size = count+1, size+len(content)
		it := &hubloov1.Item{}
		// An item that no longer decodes keeps the session's own agent; the others still get theirs.
		if proto.Unmarshal(content, it) == nil && it.GetAgentId() != "" {
			agents[rid] = it.GetAgentId()
		}
	}
	if err := rows.Err(); err != nil {
		return nil, 0, false, fmt.Errorf("read the items to backfill: %w", err)
	}
	return agents, after, count == agentBatchRows || size >= agentBatchBytes, nil
}

// backfillInBackground runs BackfillPaths, then BackfillAgents, once the service has started,
// behind the requests, and stops them when the service stops, before the database closes.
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
				if ctx.Err() != nil {
					return
				}
				done, err = BackfillAgents(ctx, db)
				switch {
				case err != nil && ctx.Err() == nil:
					log.Error().Err(err).Int("sessions", done).Msg("backfill of the agents of the items failed")
				case done > 0:
					log.Info().Int("sessions", done).Msg("agents of the items backfilled")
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
