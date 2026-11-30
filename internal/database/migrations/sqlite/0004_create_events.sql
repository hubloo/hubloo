-- The journal of the durable events. seq counts the events of each user from 1 without a gap, so a
-- client that sees a gap knows it missed one; the repository assigns it in the transaction of the
-- write, and the primary key refuses a sequence given twice. payload holds the hubloo.v1.Event
-- without its seq and time, which the columns hold.
CREATE TABLE events (
  user_id TEXT NOT NULL REFERENCES users (id),
  seq INTEGER NOT NULL,
  session_id TEXT,
  time INTEGER NOT NULL,
  payload BLOB NOT NULL,
  PRIMARY KEY (user_id, seq)
) STRICT, WITHOUT ROWID;
