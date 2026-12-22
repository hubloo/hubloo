-- What the service started the agent of a chat of a task on when its user opened it without a word, a
-- TaskStart; 0 for a session its user writes in first.
ALTER TABLE sessions ADD COLUMN task_start INTEGER NOT NULL DEFAULT 0;
