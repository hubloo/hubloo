-- A user removed keeps their row, which their events, the conversations they deleted and their
-- sessions still to purge name: deleted hides it from every query, and frees its name. A name names
-- one user among those not removed.
ALTER TABLE users ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0;

CREATE UNIQUE INDEX users_by_name ON users (name) WHERE deleted = 0;
