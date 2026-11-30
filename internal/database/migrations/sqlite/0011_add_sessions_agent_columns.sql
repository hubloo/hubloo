-- What the service keeps of the agent of a session: the summary it gave when it completed the
-- session; why the session failed, a hubloo.v1.SessionFailure, NULL while it has not; whether the
-- agent started the session it knows by executor_session_id, or the service only gave it that
-- identifier for its first start (the identifiers recorded so far all came from agents that had
-- started); and whether a new effort waits for the agent to start again.
ALTER TABLE sessions ADD COLUMN summary TEXT NOT NULL DEFAULT '';

ALTER TABLE sessions ADD COLUMN failure BLOB;

ALTER TABLE sessions ADD COLUMN executor_session_started INTEGER NOT NULL DEFAULT 1;

ALTER TABLE sessions ADD COLUMN effort_pending INTEGER NOT NULL DEFAULT 0;
