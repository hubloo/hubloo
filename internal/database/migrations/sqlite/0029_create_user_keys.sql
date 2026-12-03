-- The public keys the users sign their requests with on the network listener (docs/remote.md). id
-- is the key id, the SHA-256 of public_key, the DER of its SubjectPublicKeyInfo; last_used_at is
-- the last request signed with it, 0 for never; revoked_at is when it was revoked, 0 while it is
-- not. A revoked key keeps its row, so that it is never registered again. A user removed takes all
-- their keys along, so that the same key may pair again.
CREATE TABLE user_keys (
  id TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
  public_key BLOB NOT NULL,
  created_at INTEGER NOT NULL,
  last_used_at INTEGER NOT NULL,
  revoked_at INTEGER NOT NULL
) STRICT;

CREATE INDEX user_keys_by_user ON user_keys (user_id, created_at);
