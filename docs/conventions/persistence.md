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

- Every query is scoped to a user (`WHERE … user_id = ?`), proven by the contract suites. The one
  query made for a user that reads across users is `SessionRepository.ConversationHeldByOthers`:
  the executor keeps one history for every user of the machine, and its import, the default
  user's alone, leaves out a conversation a session of another user holds or held
  (docs/remote.md). It answers whether, never whose.
- The repository gives the identifiers: a record that comes with one is refused or not found, so a
  caller can never probe the identifiers of other users.
- Times are stored as Unix nanoseconds in UTC.
- The images of a message of the user are never stored: the agent is given them, and only its own
  conversation keeps them. The item of the message keeps a preview of each, at most 384 pixels on
  its long edge (`internal/attachment`): a JPEG, or a PNG of at most 64 KB for an image with
  transparency, drawn at 320 or 256 pixels when it would weigh more; one still heavier is
  flattened onto a mid grey in a JPEG. The import of the history makes them too from the images
  its conversations carry. A message given again to the agent that takes over from a lost one
  carries those previews in place of its images.
- The assets of the cards (docs/cards.md) are the opposite: the service copies the file a card
  shows when the card is shown, and stores it once per distinct content of a user (`card_blobs`,
  keyed by its SHA-256), with one row per use in a session (`card_assets`), so the same image shown
  in two sessions weighs once. A fork copies the rows, never the bytes. The assets a tool copied
  during a call that shows no card are deleted as the call ends, each with its content once no row
  of the user refers to it. The purge removes the rows of a deleted session, then the contents no
  row refers to any more, and `secure_delete` overwrites them: a deleted session leaves behind
  only a content another session of the user still shows. An asset is read through its user and
  its session, never by its identifier alone. Its read is the one query that does not skip a
  session marked `deleted`: the route of the assets serves them to their owner until the purge
  removes them (docs/cards.md).
- The files of the artefacts of the tasks are not in the database: a video may weigh gigabytes, and
  the agents open them by their path. They lie in clear in a folder of the data directory, under
  names that say nothing (docs/tasks.md); the rows name them, and a file no row names is deleted as
  the service starts. `Repository.AllFiles`, which reads them for that, answers no user.
- The events of a user are numbered 1, 2, 3… without a gap, which the clients rely on to notice a
  missed event. `MAX(seq) + 1` stays gap-free only because the appends of a user are serialised:
  on SQLite by the write lock every transaction takes when it begins (`_txlock=immediate`). An
  engine whose writers run side by side, such as PostgreSQL, keeps a counter row per user and locks
  it (`SELECT … FOR UPDATE`) in the transaction of the append.
- SQLite has one write lock, which a transaction takes when it begins. A write waits up to a minute
  for it (`busy_timeout`), or until its context ends: one that fails is lost, as an update of an
  agent, so a burst of writes must not reach the limit. A unit of work keeps the lock a fraction of
  a second; the store logs one that holds it, or waits for it, over a second, with the functions
  that ran it. What every request reads, as the default user, is read without a transaction, which
  would wait for the lock behind the longest write.
- A user removed is marked `deleted`, never deleted: their events, their sessions until purged and
  the conversations they deleted still name them. In the same transaction, the conversations of
  their sessions, live and deleted, join those the default user deleted, whose import reads the
  history they stay in. Every query of the users skips them, and their name is free again.
- A deleted session leaves nothing of the user behind. Its unit of work marks it and its
  sub-agents `deleted`, empties their rows of the title, folder, settings and everything else of
  the user but their items, touched paths and events, removes their read cursors and import
  states, and appends for each the session event marked `deleted`; every query skips a session
  marked so. Its events cannot go, or the numbering would have a gap: from the commit of the
  deletion on, the event log reads every event of a session marked `deleted` as that session
  event, with its sequence and time, never what it holds, so a client replaying them forgets the
  session and reads nothing of it. The purge (`internal/session/sqlite`) then removes their items
  and touched paths, and the search indexes follow by their triggers, rewrites each of their
  events into that session event and clears its `session_id`, and removes their rows once no
  event names them: the events never read whole again. The executor keeps the conversation in
  its own history: `deleted_conversations` keeps only the identifier the executor knows it by,
  and the import of the history refuses it from then on, whoever deleted it. `secure_delete`, on
  the connection and on the search indexes, overwrites what the deletion frees.
- Removing a row from a search index that overwrites what it removes costs from a fraction of a
  millisecond to half a second, with the words of the row, and rewriting the events of a long
  session takes seconds: too long for the thousands of items and events of a session to go in one
  transaction, which would hold the write lock for minutes, past the time a write waits for it,
  and the memory of all of it. So a deletion, and the clear of the items an import replaces, only
  mark the rows in their unit of work: the items a clear hides are those below the `items_from` of
  their session, its touched paths are listed in `cleared_paths`. Every query skips what is
  marked, and the purge, which answers no user and so works on the marks of all of them, removes
  it in the background, then the rows of the sessions deleted; it resumes after a restart from
  the marks. Its transactions remove one row per statement and stop once they have held the write
  lock 200 ms, less what the commit and the end of the last row added to the transaction before:
  a transaction holds the lock about 200 ms, its commit included, and past that the removal of one
  row at most. A pause of 100 ms between two lets the writes waiting through; a transaction held
  past a second is logged. The search indexes keep overwriting what they remove: the text of a
  session deleted leaves the file within minutes, never readable through the service meanwhile.

## The cache of the app

The app keeps a cache (`Cache` in `swift/Kit`) so it never opens empty. It is never a source of
truth: what the services say replaces it.

- The system SQLite, through a small wrapper of its C API (no package: a dependency the size of
  GRDB costs CI more than the wrapper costs to keep), in a file of the Caches directory of the app,
  which the system or the user may empty at any time.
- The cache holds a machine as a whole, from a reload on: the identity of its service, the cursor
  of the last event applied, the sessions the store holds (those not archived, and the archived
  ones the user opened, which the store reads on demand), the states of their modules, their git states, the
  projects of the machine, and the latest page of items of the twenty sessions opened most
  recently: of the session's own agent when the Store holds that list, of every agent otherwise,
  never of a sub-agent. A new identity, a gap the stream cannot
  replay or a Resync replace it. A page is held whole too: a page being loaded leaves the cache
  until it is loaded, and a page amended in another scope leaves it, so the cursor never counts an
  event a page lacks.
- Sessions are told apart by machine: the same id under two machines names two sessions.
- Nothing of the user is written in clear: every session, item, module state, git state and project
  is sealed with AES-GCM under a 256-bit key kept in the keychain of the device (after first
  unlock, this device only, never synced), and bound to the identifiers of its row, so a record
  copied onto another row does not open. What stays readable is only what the queries need: the
  identifiers of machines, sessions, items, modules and projects, the positions of items, the
  cursors, the identity of each service, and the state of each page (held, its scope, older items
  left, when it was last opened). A key lost, or a record that does not decrypt, erases the cache. The
  keychain needs the app to hold the keychain entitlement.
- It never holds the settings of a session: they carry keys and tokens.
- The assets of the cards (`AssetStore` in `swift/Kit`) are files of their own in a `card-assets`
  folder of the Caches directory, one folder per machine, not records of the database. Each is
  sealed with the same key, bound to its machine, session and asset, so a file copied onto another
  asset does not open, and none is named after an identifier. A file that does not open is erased
  and fetched again, and emptying the cache, or forgetting a machine, erases them. A viewer that
  reads only files, Quick Look or a player, gets the one copy of an asset in clear,
  `AssetStore.openableFile` (`CardContext.file` in the chat), and no other code writes one: in
  `card-assets/open/<launch>/`, a folder of this launch alone, under folders named by keyed hashes
  of its machine, its session and its asset, the file named after the base name of its source with
  an extension of its media type. Its folders are 0700 and the file 0600. The copies are erased as
  the chat that asked for them closes, as the app quits, as the next launch starts (what a crash
  left), and with the sealed assets as a machine is forgotten or the cache emptied.
- The version of the schema is the `user_version` of the file. A cache rebuilds faster than it
  migrates: another version, a damaged file or a record that does not decode is erased, never
  repaired or migrated. A file another process holds is waited for, never deleted.
- The Store writes it in batches, at most once a second, off the main actor: the items that changed
  are upserted into the page held, and those that left its window removed.
