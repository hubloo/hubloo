-- The task a session is a chat of, empty for an ordinary session, and what it does for it, a TaskRole.
-- Deleting a task empties both first, in the same unit of work, with the events that tell it.
ALTER TABLE sessions ADD COLUMN task_id TEXT NOT NULL DEFAULT '';
ALTER TABLE sessions ADD COLUMN task_role INTEGER NOT NULL DEFAULT 0;

CREATE INDEX sessions_by_task ON sessions (task_id, created_at) WHERE task_id <> '';
