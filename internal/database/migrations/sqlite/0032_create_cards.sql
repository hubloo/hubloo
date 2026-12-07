-- The index of the cards of the sessions: the card itself is the content of its item. key names a
-- card among those of its session, '' for a card without one; state is the CardState the card is in.
CREATE TABLE cards (
  rid INTEGER PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users (id),
  session_id TEXT NOT NULL,
  card_id TEXT NOT NULL,
  key TEXT NOT NULL,
  item_id TEXT NOT NULL,
  state INTEGER NOT NULL,
  UNIQUE (session_id, card_id)
) STRICT;

CREATE UNIQUE INDEX cards_by_key ON cards (session_id, key) WHERE key <> '';
CREATE INDEX cards_by_state ON cards (session_id, state);

-- The files the cards of a session hold, one row per use in a session; the bytes are in card_blobs,
-- under the sha256, which a fork shares with the session it comes from.
CREATE TABLE card_assets (
  rid INTEGER PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users (id),
  session_id TEXT NOT NULL,
  asset_id TEXT NOT NULL,
  sha256 TEXT NOT NULL,
  name TEXT NOT NULL,
  width INTEGER NOT NULL,
  height INTEGER NOT NULL,
  UNIQUE (session_id, asset_id)
) STRICT;

CREATE INDEX card_assets_by_blob ON card_assets (user_id, sha256);

-- The bytes of the files, one row per distinct content of a user.
CREATE TABLE card_blobs (
  rid INTEGER PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users (id),
  sha256 TEXT NOT NULL,
  media_type TEXT NOT NULL,
  size INTEGER NOT NULL,
  data BLOB NOT NULL,
  UNIQUE (user_id, sha256)
) STRICT;
