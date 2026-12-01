-- Whether a page of one agent of the session was read while its agents wait for the backfill:
-- such a page reads every item of the session, so the backfill takes these sessions first.
ALTER TABLE items_agent_pending ADD COLUMN read INTEGER NOT NULL DEFAULT 0;
