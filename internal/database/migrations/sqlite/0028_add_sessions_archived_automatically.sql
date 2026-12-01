-- Whether the service archived the session on its own, as when its pull request merged, rather
-- than the user; 0 for a session not archived.
ALTER TABLE sessions ADD COLUMN archived_automatically INTEGER NOT NULL DEFAULT 0;
