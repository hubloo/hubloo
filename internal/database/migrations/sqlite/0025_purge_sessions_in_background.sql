-- A session deleted, or whose items an import cleared, is hidden at once and emptied in the
-- background: removing thousands of rows from the search indexes, which overwrite what they remove
-- (secure-delete), takes seconds, too long to hold the write lock. deleted hides a session with
-- everything it holds; items_from hides the items of a session below that position, those cleared;
-- cleared_paths holds the touched paths cleared; purge marks a session whose rows hidden are not
-- all removed yet.
ALTER TABLE sessions ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0;

ALTER TABLE sessions ADD COLUMN items_from INTEGER NOT NULL DEFAULT 0;

ALTER TABLE sessions ADD COLUMN purge INTEGER NOT NULL DEFAULT 0;

CREATE INDEX sessions_to_purge ON sessions (rid) WHERE purge = 1;

CREATE TABLE cleared_paths (
  rid INTEGER PRIMARY KEY REFERENCES session_paths (rid) ON DELETE CASCADE
) STRICT;
