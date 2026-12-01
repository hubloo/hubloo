package sqlite

import (
	"context"
	"database/sql"
	"fmt"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
)

const (
	// purgeBudget is about how long a batch of the purge holds the write lock: every other write
	// waits for it. Removing a row from the search indexes, which overwrite what they remove, takes
	// from a fraction of a millisecond to a few, with the words of the row.
	purgeBudget = 200 * time.Millisecond
	// purgePause leaves the write lock to the writes waiting for it between two batches.
	purgePause = 100 * time.Millisecond
	// purgeFirstBatch and purgeMaxBatch bound the number of rows of a batch, which grows or shrinks
	// to keep within purgeBudget.
	purgeFirstBatch = 100
	purgeMaxBatch   = 500
	// purgePoll is how often the purge looks for rows to remove once it removed them all.
	purgePoll = 2 * time.Second
)

// pending tells whether rows wait for the purge, reading only.
const pending = `SELECT EXISTS (SELECT 1 FROM sessions WHERE purge = 1) OR EXISTS (SELECT 1 FROM cleared_paths)`

// purgeSteps are the statements of a batch of the purge, in order, each given the size of the batch
// when it takes one: a batch runs the first that removes a row. The items and the touched paths of
// the sessions go first; a session deleted goes once it holds none and has no sub-agent left, and
// a session cleared is no longer marked once it hides none.
var purgeSteps = []struct {
	query   string
	limited bool
}{
	{`DELETE FROM items WHERE rid IN (
		SELECT i.rid FROM sessions s CROSS JOIN items i ON i.session_id = s.id
		WHERE s.purge = 1 AND (s.deleted = 1 OR i.position < s.items_from) LIMIT ?)`, true},
	{`DELETE FROM session_paths WHERE rid IN (
		SELECT rid FROM cleared_paths
		UNION ALL
		SELECT p.rid FROM sessions s CROSS JOIN session_paths p ON p.session_id = s.id
		WHERE s.purge = 1 AND s.deleted = 1
		LIMIT ?)`, true},
	{`DELETE FROM sessions WHERE purge = 1 AND deleted = 1
		AND NOT EXISTS (SELECT 1 FROM items i WHERE i.session_id = sessions.id)
		AND NOT EXISTS (SELECT 1 FROM session_paths p WHERE p.session_id = sessions.id)
		AND NOT EXISTS (SELECT 1 FROM sessions c WHERE c.parent_session_id = sessions.id)`, false},
	{
		`UPDATE sessions SET purge = 0 WHERE purge = 1 AND deleted = 0
		AND NOT EXISTS (SELECT 1 FROM items i WHERE i.session_id = sessions.id AND i.position < sessions.items_from)`,
		false,
	},
}

// PurgeBatch removes, in one short transaction, at most limit of the rows the sessions hide: the
// items and the touched paths of the sessions deleted, and those an import cleared; then the
// sessions deleted, once empty. It returns how many rows it changed, 0 once nothing is left.
func PurgeBatch(ctx context.Context, db *sql.DB, limit int) (int64, error) {
	var changed int64
	err := database.InTx(ctx, db, func(tx database.Conn) error {
		for _, step := range purgeSteps {
			var args []any
			if step.limited {
				args = append(args, limit)
			}
			result, err := tx.ExecContext(ctx, step.query, args...)
			if err != nil {
				return fmt.Errorf("purge the sessions: %w", err)
			}
			if changed, err = result.RowsAffected(); err != nil {
				return fmt.Errorf("purge the sessions: %w", err)
			}
			if changed > 0 {
				return nil
			}
		}
		return nil
	})
	if err != nil {
		return 0, err
	}
	return changed, nil
}

// Purge runs batches of the purge until nothing is left, each sized to hold the write lock about
// purgeBudget and followed by a pause for the writes waiting, and returns how many rows it changed.
// It stops at the first failure or when ctx is done; what it has not removed stays hidden.
func Purge(ctx context.Context, db *sql.DB) (int64, error) {
	var total int64
	var waiting bool
	if err := db.QueryRowContext(ctx, pending).Scan(&waiting); err != nil {
		return 0, fmt.Errorf("look for sessions to purge: %w", err)
	}
	if !waiting {
		return 0, nil
	}
	limit := purgeFirstBatch
	for {
		start := time.Now()
		changed, err := PurgeBatch(ctx, db, limit)
		if err != nil {
			return total, err
		}
		if changed == 0 {
			return total, nil
		}
		total += changed
		switch took := time.Since(start); {
		case took > purgeBudget:
			limit = max(limit/2, 1)
		case took < purgeBudget/2:
			limit = min(limit*2, purgeMaxBatch)
		}
		select {
		case <-ctx.Done():
			return total, fmt.Errorf("purge the sessions: %w", ctx.Err())
		case <-time.After(purgePause):
		}
	}
}

// purgeInBackground runs Purge once the service has started, then every purgePoll, behind the
// requests, and stops it when the service stops, before the database closes.
func purgeInBackground(lc fx.Lifecycle, db *sql.DB, log zerolog.Logger) {
	ctx, cancel := context.WithCancel(context.Background())
	var wg sync.WaitGroup
	lc.Append(fx.Hook{
		OnStart: func(context.Context) error {
			wg.Go(func() {
				for {
					start := time.Now()
					changed, err := Purge(ctx, db)
					switch {
					case err != nil && ctx.Err() == nil:
						log.Error().Err(err).Int64("rows", changed).Msg("purge of the sessions failed")
					case changed > 0:
						log.Info().Int64("rows", changed).Dur("took", time.Since(start)).Msg("sessions purged")
					}
					select {
					case <-ctx.Done():
						return
					case <-time.After(purgePoll):
					}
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
