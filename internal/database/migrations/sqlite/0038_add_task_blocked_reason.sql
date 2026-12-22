-- What blocks a task, in the words of whoever blocked it: empty when nobody said, and for a task that is
-- not blocked. The review of a pull request says why its reviewer cannot go on, 0 while it does.
ALTER TABLE tasks ADD COLUMN blocked_reason TEXT NOT NULL DEFAULT '';
ALTER TABLE task_execution_reviews ADD COLUMN blocked INTEGER NOT NULL DEFAULT 0;
