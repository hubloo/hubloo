-- When the following of the new conversations of the history last looked at it, 0 for never: the
-- conversations written since, while the service was stopped or the following off, are caught up
-- when it follows again.
ALTER TABLE machine_user_settings ADD COLUMN followed_at INTEGER NOT NULL DEFAULT 0;
