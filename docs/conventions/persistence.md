# Persistence

## Layout

- The repository interfaces live in their domain package (`internal/session`, …), in our
  vocabulary; no SQL leaks out of them.
- The implementations live in a sub-package named after the engine (`internal/session/sqlite`).
- The database itself is opened by `internal/database/<engine>`; the schema lives in
  `internal/database/migrations/<engine>/`, one SQL file per migration, applied in the order of
  their names and recorded in `schema_migrations`. A migration is committed alone:
  `feat(migration): <snake_name>`.
- Writes that must land together (an item and the event announcing it) go through a unit of work,
  `store.Store.WithTx`, whose repositories share one transaction. `fn` uses only the repositories
  of its `Tx` with the `ctx` it is given: a unit of work inside another, or a repository outside
  it, fails at once with `store.ErrNested` rather than waiting for the lock. When a unit of work is
  undone, the records it was given get back what the repositories set in them, so a retry can give
  them again.

## database/sql, not GORM

The repositories speak `database/sql` with hand-written SQL:

- their records are protobuf messages, which GORM cannot map without a second set of structs;
- their writes lean on the engine (a position assigned inside the `INSERT`, a sequence returned by
  `RETURNING`, a search index kept by triggers), which GORM would only pass through as raw SQL;
- GORM's implicit behaviors (timestamps filled on save, zero values skipped on update) would hide
  what a repository writes.

A PostgreSQL implementation brings its own SQL and migrations, and passes the same contract suites.

## Rules

- Every query is scoped to a user (`WHERE … user_id = ?`), proven by the contract suites.
- The repository gives the identifiers: a record that comes with one is refused or not found, so a
  caller can never probe the identifiers of other users.
- Times are stored as Unix nanoseconds in UTC.
- The events of a user are numbered 1, 2, 3… without a gap, which the clients rely on to notice a
  missed event. `MAX(seq) + 1` stays gap-free only because the appends of a user are serialised:
  on SQLite by the write lock every transaction takes when it begins (`_txlock=immediate`). An
  engine whose writers run side by side, such as PostgreSQL, keeps a counter row per user and locks
  it (`SELECT … FOR UPDATE`) in the transaction of the append.
