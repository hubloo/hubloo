-- The session a fork was forked from; empty for any other session. No foreign key: the fork
-- outlives the session it came from.
ALTER TABLE sessions ADD COLUMN forked_from_session_id TEXT NOT NULL DEFAULT '';
