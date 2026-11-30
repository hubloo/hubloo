-- The events of a session, which the deletion of the session rewrites.
CREATE INDEX events_by_session ON events (user_id, session_id) WHERE session_id IS NOT NULL;
