-- The conversations of the executor whose session the user deleted, by the identifier the executor
-- knows them by: the executor keeps them in its own history, which the import would otherwise bring
-- back as new sessions. Only identifiers are kept, nothing of the conversation.
CREATE TABLE deleted_conversations (
  user_id TEXT NOT NULL REFERENCES users (id),
  executor_session_id TEXT NOT NULL,
  deleted_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, executor_session_id)
) STRICT, WITHOUT ROWID;
