-- The users, owners of everything the other tables hold. Times are Unix nanoseconds in UTC: they
-- sort as numbers and keep the precision of a protobuf timestamp.
CREATE TABLE users (
  id TEXT NOT NULL PRIMARY KEY,
  name TEXT NOT NULL,
  created_at INTEGER NOT NULL
) STRICT;
