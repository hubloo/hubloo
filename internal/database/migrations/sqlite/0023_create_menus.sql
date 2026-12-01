-- The menus the agents gave, such as their models and their slash commands, so that a menu opens at
-- once after the service starts again. key names what the menu depends on: the agent, the folder
-- and the settings it runs with, by their digest; data is the menu, encoded; refreshed_at is when an
-- agent last gave it.
CREATE TABLE menus (
  user_id TEXT NOT NULL REFERENCES users (id),
  key TEXT NOT NULL,
  data BLOB NOT NULL,
  refreshed_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, key)
) STRICT, WITHOUT ROWID;
