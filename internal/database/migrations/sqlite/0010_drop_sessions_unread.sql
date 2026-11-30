-- The unread flag of a session comes from the read cursor of its user, never stored on the session.
ALTER TABLE sessions DROP COLUMN unread;
