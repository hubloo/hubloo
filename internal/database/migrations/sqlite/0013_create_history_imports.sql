-- A session imported from the history an executor keeps outside the service is marked imported for
-- good; its executor_session_id is the identifier of the conversation. history_imports holds, while
-- the import owns such a session, where the last import of its conversation stopped: cursor is the
-- JSON object of the position read in each file of the conversation, open the JSON object of the
-- item of each tool call still waiting for its result, by tool_use_id; path, size and title describe
-- the conversation as last imported. The row goes with its session, of the same user, which the
-- foreign key on (session_id, user_id) enforces.
ALTER TABLE sessions ADD COLUMN imported INTEGER NOT NULL DEFAULT 0;

CREATE TABLE history_imports (
  session_id TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL,
  cursor TEXT NOT NULL,
  open TEXT NOT NULL,
  path TEXT NOT NULL,
  size INTEGER NOT NULL,
  title TEXT NOT NULL,
  updated_at INTEGER NOT NULL,
  FOREIGN KEY (session_id, user_id) REFERENCES sessions (id, user_id) ON DELETE CASCADE
) STRICT, WITHOUT ROWID;
