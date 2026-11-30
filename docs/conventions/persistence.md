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
- A deleted session leaves nothing of the user behind: its row goes with its sub-agents, and their
  items, touched paths, read cursors and import states with them (`ON DELETE CASCADE`, and the
  search indexes by their triggers). Its events cannot go, or the numbering would have a gap: each is replaced with the
  session event marked `deleted`, keeping its sequence and time, and one more such event is
  appended. A client replaying them forgets the session and reads nothing of it. The executor
  keeps the conversation in its own history: `deleted_conversations` keeps only the identifier the
  executor knows it by, and the import of the history refuses it from then on. `secure_delete`,
  on the connection and on the search indexes, overwrites what the deletion frees.

## The cache of the app

The app keeps a cache (`Cache` in `swift/Kit`) so it never opens empty. It is never a source of
truth: what the services say replaces it.

- The system SQLite, through a small wrapper of its C API (no package: a dependency the size of
  GRDB costs CI more than the wrapper costs to keep), in a file of the Caches directory of the app,
  which the system or the user may empty at any time.
- The cache holds a machine as a whole, from a reload on: the identity of its service, the cursor
  of the last event applied, the sessions, the states of their modules, their git states, the
  projects of the machine, and the latest page of items of the twenty sessions opened most
  recently. A new identity, a gap the stream cannot
  replay or a Resync replace it. A page is held whole too: a page being loaded leaves the cache
  until it is loaded, so the cursor never counts an event a page lacks.
- Sessions are told apart by machine: the same id under two machines names two sessions.
- Nothing of the user is written in clear: every session, item, module state, git state and project
  is sealed with AES-GCM under a 256-bit key kept in the keychain of the device (after first
  unlock, this device only, never synced), and bound to the identifiers of its row, so a record
  copied onto another row does not open. What stays readable is only what the queries need: the
  identifiers of machines, sessions, items, modules and projects, the positions of items, the
  cursors, the identity of each service, and the state of each page (held, older items left, when
  it was last opened). A key lost, or a record that does not decrypt, erases the cache. The
  keychain needs the app to hold the keychain entitlement.
- It never holds the settings of a session: they carry keys and tokens.
- The version of the schema is the `user_version` of the file. A cache rebuilds faster than it
  migrates: another version, a damaged file or a record that does not decode is erased, never
  repaired or migrated. A file another process holds is waited for, never deleted.
- The Store writes it in batches, at most once a second, off the main actor: the items that changed
  are upserted into the page held, and those that left its window removed.
