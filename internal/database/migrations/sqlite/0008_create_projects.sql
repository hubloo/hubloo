-- The projects of the users. A project with a remote is known by it, one per user; a local project,
-- whose remote is empty, by its folder. The two partial indexes enforce each identity, and the
-- repository upserts against the one of the project.
CREATE TABLE projects (
  id TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users (id),
  name TEXT NOT NULL,
  remote TEXT NOT NULL,
  folder TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
) STRICT;

CREATE UNIQUE INDEX projects_by_remote ON projects (user_id, remote) WHERE remote <> '';

CREATE UNIQUE INDEX projects_by_folder ON projects (user_id, folder) WHERE remote = '';

CREATE INDEX projects_by_user ON projects (user_id, updated_at);
