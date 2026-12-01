-- The limits of the subscription the agents of each account of each user on this machine last
-- reported, one row per limit in the order the agent gave them, so that the inspector shows them
-- before any agent runs. account names the account by the folder of the configuration of Claude
-- Code it logs in from, empty for the default one, never by a secret. fraction is the share used,
-- from 0 to 1; status is where the limit stands, 0 for unknown; reset_at is when it resets, 0 when
-- unknown.
CREATE TABLE user_limits (
  user_id TEXT NOT NULL REFERENCES users (id),
  account TEXT NOT NULL,
  position INTEGER NOT NULL,
  kind TEXT NOT NULL,
  fraction REAL NOT NULL,
  status INTEGER NOT NULL,
  reset_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, account, position)
) STRICT;
