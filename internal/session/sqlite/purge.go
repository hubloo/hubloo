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
	"github.com/hubloo/hubloo/internal/event"
	eventsqlite "github.com/hubloo/hubloo/internal/event/sqlite"
)

const (
	// purgeBudget is about how long a batch of the purge holds the write lock, its commit included:
	// every other write waits for it. A batch removes its rows one at a time and stops once it has
	// spent the budget less its reserve, so it passes the budget by the removal of one row at most,
	// as long as its commit costs what the last one did: removing a row from the search indexes,
	// which overwrite what they remove, takes from a fraction of a millisecond to half a second,
	// with the words of the row.
	purgeBudget = 200 * time.Millisecond
	// purgePause leaves the write lock to the writes waiting for it between two batches.
	purgePause = 100 * time.Millisecond
	// purgeSlow is how long a batch may hold the write lock before the purge warns: every write
	// of the service waited behind it.
	purgeSlow = time.Second
	// purgePick is how many rows a step looks up at once, to remove them one at a time.
	purgePick = 64
	// purgePoll is how often the purge looks for rows to remove once it removed them all.
	purgePoll = 2 * time.Second
)

// pending tells whether rows wait for the purge, reading only.
const pending = `SELECT EXISTS (SELECT 1 FROM sessions WHERE purge = 1) OR EXISTS (SELECT 1 FROM cleared_paths)`

// purgeStep removes rows of a step of the purge until none is left or the batch has spent its
// budget, and returns how many it changed and whether the budget stopped it.
type purgeStep func(ctx context.Context, tx database.Conn, spent func() bool) (int64, bool, error)

// purgeSteps are the steps of a batch of the purge, in order. The items and the touched paths of
// the sessions go first, then their cards and assets and the bytes no asset holds any more, and the
// events of the sessions deleted are erased; a session deleted goes once it holds none, no event
// names it and it has no sub-agent left, and a session cleared is no
// longer marked once it hides none. The log reads the events of a session as deleted only while
// its row says so: the row outlives them. The items of a session cleared are looked up below its
// items_from alone, never through the items it shows, as the step looks them up again every
// purgePick rows.
var purgeSteps = []purgeStep{
	byRid(`SELECT i.rid FROM sessions s CROSS JOIN items i ON i.session_id = s.id
		WHERE s.purge = 1 AND s.deleted = 1
		UNION ALL
		SELECT i.rid FROM sessions s CROSS JOIN items i ON i.session_id = s.id AND i.position < s.items_from
		WHERE s.purge = 1 AND s.deleted = 0
		LIMIT ?`,
		`DELETE FROM items WHERE rid = ?`, "an item"),
	byRid(`SELECT rid FROM cleared_paths
		UNION ALL
		SELECT p.rid FROM sessions s CROSS JOIN session_paths p ON p.session_id = s.id
		WHERE s.purge = 1 AND s.deleted = 1
		LIMIT ?`,
		`DELETE FROM session_paths WHERE rid = ?`, "a touched path"),
	byRid(`SELECT c.rid FROM sessions s CROSS JOIN cards c ON c.session_id = s.id
		WHERE s.purge = 1 AND s.deleted = 1
		LIMIT ?`,
		`DELETE FROM cards WHERE rid = ?`, "a card"),
	byRid(`SELECT a.rid FROM sessions s CROSS JOIN card_assets a ON a.session_id = s.id
		WHERE s.purge = 1 AND s.deleted = 1
		LIMIT ?`,
		`DELETE FROM card_assets WHERE rid = ?`, "an asset of a card"),
	byRid(`SELECT b.rid FROM card_blobs b
		WHERE NOT EXISTS (SELECT 1 FROM card_assets a WHERE a.user_id = b.user_id AND a.sha256 = b.sha256)
		LIMIT ?`,
		`DELETE FROM card_blobs WHERE rid = ?`, "the bytes of an asset"),
	eraseEvents,
	once("delete the sessions deleted", `DELETE FROM sessions WHERE purge = 1 AND deleted = 1
		AND NOT EXISTS (SELECT 1 FROM items i WHERE i.session_id = sessions.id)
		AND NOT EXISTS (SELECT 1 FROM session_paths p WHERE p.session_id = sessions.id)
		AND NOT EXISTS (SELECT 1 FROM cards c WHERE c.session_id = sessions.id)
		AND NOT EXISTS (SELECT 1 FROM card_assets a WHERE a.session_id = sessions.id)
		AND NOT EXISTS (SELECT 1 FROM events e WHERE e.user_id = sessions.user_id AND e.session_id = sessions.id)
		AND NOT EXISTS (SELECT 1 FROM sessions c WHERE c.parent_session_id = sessions.id)`),
	once("unmark the sessions cleared", `UPDATE sessions SET purge = 0 WHERE purge = 1 AND deleted = 0
		AND NOT EXISTS (SELECT 1 FROM items i WHERE i.session_id = sessions.id AND i.position < sessions.items_from)`),
}

// byRid returns the step that deletes, one statement each, the rows whose rid pick selects, given
// how many it may select; row names one in its errors.
func byRid(pick, remove, row string) purgeStep {
	return func(ctx context.Context, tx database.Conn, spent func() bool) (int64, bool, error) {
		return oneByOne(spent,
			func() ([]int64, error) { return rids(ctx, tx, pick, row) },
			func(rid int64) (int64, error) { return exec(ctx, tx, "delete "+row, remove, rid) })
	}
}

// journaled names an event of a session deleted.
type journaled struct {
	userID    string
	seq       int64
	sessionID string
}

// eraseEvents replaces each event of the sessions deleted with Deleted(sessionID), keeping its
// sequence and time, as the log reads it meanwhile, and lets go of its session.
func eraseEvents(ctx context.Context, tx database.Conn, spent func() bool) (int64, bool, error) {
	return oneByOne(spent,
		func() ([]journaled, error) {
			rows, err := tx.QueryContext(ctx, `SELECT e.user_id, e.seq, e.session_id
				FROM sessions s CROSS JOIN events e ON e.user_id = s.user_id AND e.session_id = s.id
				WHERE s.purge = 1 AND s.deleted = 1 LIMIT ?`, purgePick)
			if err != nil {
				return nil, fmt.Errorf("find the events of the sessions: %w", err)
			}
			defer func() { _ = rows.Close() }()
			var picked []journaled
			for rows.Next() {
				var e journaled
				if err := rows.Scan(&e.userID, &e.seq, &e.sessionID); err != nil {
					return nil, fmt.Errorf("find the events of the sessions: %w", err)
				}
				picked = append(picked, e)
			}
			if err := rows.Err(); err != nil {
				return nil, fmt.Errorf("find the events of the sessions: %w", err)
			}
			return picked, nil
		},
		func(e journaled) (int64, error) {
			payload, err := eventsqlite.Payload(event.Deleted(e.sessionID))
			if err != nil {
				return 0, err //nolint:wrapcheck // already says what failed
			}
			return exec(ctx, tx, "rewrite an event",
				`UPDATE events SET payload = ?, session_id = NULL WHERE user_id = ? AND seq = ?`, payload, e.userID, e.seq)
		})
}

// once returns the step that runs query once, which doing says in its errors.
func once(doing, query string) purgeStep {
	return func(ctx context.Context, tx database.Conn, spent func() bool) (int64, bool, error) {
		changed, err := exec(ctx, tx, doing, query)
		if err != nil {
			return 0, false, err
		}
		return changed, changed > 0 && spent(), nil
	}
}

// oneByOne removes the rows pick selects, one at a time, until pick selects none or the budget is
// spent after a removal.
func oneByOne[K any](spent func() bool, pick func() ([]K, error), remove func(K) (int64, error)) (int64, bool, error) {
	var changed int64
	for {
		keys, err := pick()
		if err != nil {
			return changed, false, err
		}
		var removed int64
		for _, key := range keys {
			n, err := remove(key)
			if err != nil {
				return changed, false, err
			}
			changed, removed = changed+n, removed+n
			if n > 0 && spent() {
				return changed, true, nil
			}
		}
		// A pick none of whose rows went would be picked again.
		if removed == 0 {
			return changed, false, nil
		}
	}
}

// rids returns the rids pick selects, given purgePick; row names one in its errors.
func rids(ctx context.Context, tx database.Conn, pick, row string) ([]int64, error) {
	rows, err := tx.QueryContext(ctx, pick, purgePick)
	if err != nil {
		return nil, fmt.Errorf("find %s to purge: %w", row, err)
	}
	defer func() { _ = rows.Close() }()
	var picked []int64
	for rows.Next() {
		var rid int64
		if err := rows.Scan(&rid); err != nil {
			return nil, fmt.Errorf("find %s to purge: %w", row, err)
		}
		picked = append(picked, rid)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("find %s to purge: %w", row, err)
	}
	return picked, nil
}

// exec runs a statement of the purge, which doing says in its errors, and returns how many rows it
// changed.
func exec(ctx context.Context, tx database.Conn, doing, query string, args ...any) (int64, error) {
	result, err := tx.ExecContext(ctx, query, args...)
	if err != nil {
		return 0, fmt.Errorf("%s: %w", doing, err)
	}
	changed, err := result.RowsAffected()
	if err != nil {
		return 0, fmt.Errorf("%s: %w", doing, err)
	}
	return changed, nil
}

// purger runs the purge with its budget, its pause and its clock.
type purger struct {
	db     *sql.DB
	log    zerolog.Logger
	budget time.Duration
	pause  time.Duration
	now    func() time.Time
	// reserve is what the next batch leaves of its budget to the end of its last removal and to
	// its commit, which hold the write lock too: what the last batch stopped by its budget took
	// past the point it stopped at.
	reserve time.Duration
}

// batch runs the steps in order in one transaction, each removing its rows one at a time, and
// stops once a removal ends past the budget less the reserve, at least a quarter of the budget,
// which the transaction counts from when it holds the write lock; a step with nothing left gives
// way to the next. It returns how many rows it changed, 0 once nothing is left, and how long it
// held the write lock.
func (p *purger) batch(ctx context.Context) (int64, time.Duration, error) {
	var (
		changed int64
		start   time.Time
		stopped bool
	)
	until := max(p.budget-p.reserve, p.budget/4)
	err := database.InTx(ctx, p.db, func(tx database.Conn) error {
		// The transaction took the write lock as it began (_txlock=immediate).
		start = p.now()
		spent := func() bool { return p.now().Sub(start) >= until }
		for _, step := range purgeSteps {
			n, stop, err := step(ctx, tx, spent)
			if err != nil {
				return fmt.Errorf("purge the sessions: %w", err)
			}
			changed += n
			if stop {
				stopped = true
				return nil
			}
		}
		return nil
	})
	if err != nil {
		return 0, 0, err
	}
	held := p.now().Sub(start)
	if stopped {
		p.reserve = held - until
	}
	return changed, held, nil
}

// run runs batches until nothing is left, each followed by a pause for the writes waiting, and
// returns how many rows they changed.
func (p *purger) run(ctx context.Context) (int64, error) {
	var waiting bool
	if err := p.db.QueryRowContext(ctx, pending).Scan(&waiting); err != nil {
		return 0, fmt.Errorf("look for sessions to purge: %w", err)
	}
	if !waiting {
		return 0, nil
	}
	var total int64
	for {
		changed, held, err := p.batch(ctx)
		if err != nil {
			return total, err
		}
		if changed == 0 {
			return total, nil
		}
		total += changed
		if held > purgeSlow {
			p.log.Warn().Dur("held", held).Int64("rows", changed).Msg("a batch of the purge held the write lock long")
		}
		select {
		case <-ctx.Done():
			return total, fmt.Errorf("purge the sessions: %w", ctx.Err())
		case <-time.After(p.pause):
		}
	}
}

// PurgeBatch removes, in one transaction, rows the sessions hide: the items and the touched paths
// of the sessions deleted, and those an import cleared; then it erases the events of the sessions
// deleted, and removes those sessions once empty. It removes them one at a time and stops once its
// removals have held the write lock for budget. It returns how many rows it changed, 0 once
// nothing is left.
func PurgeBatch(ctx context.Context, db *sql.DB, budget time.Duration) (int64, error) {
	changed, _, err := (&purger{db: db, budget: budget, now: time.Now}).batch(ctx)
	return changed, err
}

// Purge runs batches of the purge until nothing is left, each holding the write lock about
// purgeBudget, its commit included, and followed by a pause for the writes waiting, and returns
// how many rows it changed; it warns on log of a batch that held the lock past purgeSlow. It stops
// at the first failure or when ctx is done; what it has not removed stays hidden.
func Purge(ctx context.Context, db *sql.DB, log zerolog.Logger) (int64, error) {
	return (&purger{db: db, log: log, budget: purgeBudget, pause: purgePause, now: time.Now}).run(ctx)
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
					changed, err := Purge(ctx, db, log)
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
