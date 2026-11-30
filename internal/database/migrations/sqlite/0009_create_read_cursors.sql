-- Where each user read each session up to, and where its agent last wrote something the user has to
-- see (an answer, a question, a permission, a plan), both as sequences of the events of the user. A
-- session is unread when written_seq > read_seq.
CREATE TABLE read_cursors (
  user_id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  read_seq INTEGER NOT NULL,
  written_seq INTEGER NOT NULL,
  PRIMARY KEY (user_id, session_id),
  FOREIGN KEY (session_id, user_id) REFERENCES sessions (id, user_id) ON DELETE CASCADE
) STRICT, WITHOUT ROWID;
