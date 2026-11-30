-- The commands of the users, by the identifier the app gave each, so that a command sent twice
-- applies once. session_id is empty for a command that creates its session; result is what the
-- command produced that a repeat answers, such as the session it created.
CREATE TABLE commands (
  user_id TEXT NOT NULL REFERENCES users (id),
  session_id TEXT NOT NULL,
  command_id TEXT NOT NULL,
  result TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, session_id, command_id)
) STRICT, WITHOUT ROWID;
