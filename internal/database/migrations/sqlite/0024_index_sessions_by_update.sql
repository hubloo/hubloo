-- The sessions of a user in the order of the list, the most recently updated first and the
-- identifier breaking a tie, with the archived ones and without them: each page reads its rows
-- straight from one of these, rather than sorting every session of the user.
DROP INDEX sessions_by_user;

CREATE INDEX sessions_by_user ON sessions (user_id, archived, updated_at DESC, id DESC);

CREATE INDEX sessions_by_update ON sessions (user_id, updated_at DESC, id DESC);
