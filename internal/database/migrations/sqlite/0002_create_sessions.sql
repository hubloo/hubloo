-- The sessions of the users. rid is the stable rowid the search index points at: an implicit rowid
-- may change on VACUUM. settings holds a hubloo.v1.SessionSettings, pending_permission a
-- hubloo.v1.PermissionRequest. The parent of a sub-agent belongs to the same user, which the
-- foreign key on (parent_session_id, user_id) enforces.
CREATE TABLE sessions (
  rid INTEGER PRIMARY KEY,
  id TEXT NOT NULL UNIQUE,
  user_id TEXT NOT NULL REFERENCES users (id),
  machine_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  title TEXT NOT NULL,
  state INTEGER NOT NULL,
  cwd TEXT NOT NULL,
  settings BLOB NOT NULL,
  unread INTEGER NOT NULL,
  archived INTEGER NOT NULL,
  parent_session_id TEXT,
  executor_session_id TEXT,
  pending_permission BLOB,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  UNIQUE (id, user_id),
  FOREIGN KEY (parent_session_id, user_id) REFERENCES sessions (id, user_id)
) STRICT;

CREATE INDEX sessions_by_user ON sessions (user_id, archived, updated_at);

CREATE INDEX sessions_by_parent ON sessions (parent_session_id, user_id);

-- The executor knows a session by its own identifier: importing it twice finds the first one.
CREATE UNIQUE INDEX sessions_by_executor ON sessions (user_id, executor_session_id)
  WHERE executor_session_id IS NOT NULL;
