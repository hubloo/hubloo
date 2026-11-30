-- The items of the sessions. content holds the hubloo.v1.Item without its identity (id, session,
-- position, creation), which the columns hold; text is the part of it the search indexes. rid is
-- the stable rowid the search index points at. An item belongs to a session of its own user, which
-- the foreign key on (session_id, user_id) enforces.
CREATE TABLE items (
  rid INTEGER PRIMARY KEY,
  id TEXT NOT NULL UNIQUE,
  session_id TEXT NOT NULL,
  user_id TEXT NOT NULL,
  position INTEGER NOT NULL,
  content BLOB NOT NULL,
  text TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  UNIQUE (session_id, position),
  FOREIGN KEY (session_id, user_id) REFERENCES sessions (id, user_id) ON DELETE CASCADE
) STRICT;
