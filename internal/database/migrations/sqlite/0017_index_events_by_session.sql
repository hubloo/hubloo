-- The events of a session. The purge of a deleted session rewrites each and clears its session_id,
-- so that, of a deleted session, the index only finds the events left to rewrite.
CREATE INDEX events_by_session ON events (user_id, session_id) WHERE session_id IS NOT NULL;
