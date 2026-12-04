package sqlite

import (
	"context"
	"database/sql"
	"time"

	"github.com/rs/zerolog"
)

// ListQuery exposes listQuery to the tests of its query plans.
var ListQuery = listQuery

// HeldByOthers exposes the query of ConversationHeldByOthers to the test of its plan.
const HeldByOthers = heldByOthers

// PurgeBatches returns what runs the batches of Purge one after the other on the clock now, each
// returning how long it held the write lock too.
func PurgeBatches(db *sql.DB, budget time.Duration, now func() time.Time) func(ctx context.Context) (int64, time.Duration, error) {
	return (&purger{db: db, budget: budget, now: now}).batch
}

// PurgeWith runs Purge with the budget, the pause and the clock given.
func PurgeWith(ctx context.Context, db *sql.DB, log zerolog.Logger, budget, pause time.Duration, now func() time.Time) (int64, error) {
	return (&purger{db: db, log: log, budget: budget, pause: pause, now: now}).run(ctx)
}
