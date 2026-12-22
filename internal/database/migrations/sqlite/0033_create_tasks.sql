-- The spaces the tasks of a user are in, in the order of position.
CREATE TABLE spaces (
  id TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users (id),
  name TEXT NOT NULL,
  position INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
) STRICT;

CREATE INDEX spaces_by_user ON spaces (user_id, position);

-- The tasks, a tree in each space: parent_id is NULL at the top. status is the TaskStatus; position
-- orders the tasks of one parent, or those at the top of a space. What a task holds, its sub-tasks
-- included, goes with it.
CREATE TABLE tasks (
  id TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users (id),
  space_id TEXT NOT NULL REFERENCES spaces (id) ON DELETE CASCADE,
  parent_id TEXT REFERENCES tasks (id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  description TEXT NOT NULL,
  status INTEGER NOT NULL,
  position INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
) STRICT;

CREATE INDEX tasks_by_space ON tasks (space_id, position);
CREATE INDEX tasks_by_parent ON tasks (parent_id, position);

-- The folders of each task, in the order of position, each known by its path on this machine.
CREATE TABLE task_folders (
  task_id TEXT NOT NULL REFERENCES tasks (id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  name TEXT NOT NULL,
  path TEXT NOT NULL,
  remote TEXT NOT NULL,
  place TEXT NOT NULL,
  PRIMARY KEY (task_id, position)
) STRICT, WITHOUT ROWID;

-- The tasks each task waits for.
CREATE TABLE task_waits (
  task_id TEXT NOT NULL REFERENCES tasks (id) ON DELETE CASCADE,
  waits_for_id TEXT NOT NULL REFERENCES tasks (id) ON DELETE CASCADE,
  PRIMARY KEY (task_id, waits_for_id)
) STRICT, WITHOUT ROWID;

CREATE INDEX task_waits_by_target ON task_waits (waits_for_id);

CREATE TABLE task_criteria (
  id TEXT NOT NULL PRIMARY KEY,
  task_id TEXT NOT NULL REFERENCES tasks (id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  text TEXT NOT NULL,
  done INTEGER NOT NULL
) STRICT;

CREATE INDEX task_criteria_by_task ON task_criteria (task_id, position);

CREATE TABLE task_comments (
  id TEXT NOT NULL PRIMARY KEY,
  task_id TEXT NOT NULL REFERENCES tasks (id) ON DELETE CASCADE,
  text TEXT NOT NULL,
  created_at INTEGER NOT NULL
) STRICT;

CREATE INDEX task_comments_by_task ON task_comments (task_id, created_at);

-- The artefacts of the tasks at the top, one row per kind and name; kind is the ArtefactKind.
CREATE TABLE task_artefacts (
  id TEXT NOT NULL PRIMARY KEY,
  task_id TEXT NOT NULL REFERENCES tasks (id) ON DELETE CASCADE,
  kind INTEGER NOT NULL,
  name TEXT NOT NULL,
  UNIQUE (task_id, kind, name)
) STRICT;

-- The versions of the artefacts, from 1. file names a file of the artefacts folder, whose bytes are
-- on the disk; it is empty for a link, which has a url.
CREATE TABLE task_artefact_versions (
  artefact_id TEXT NOT NULL REFERENCES task_artefacts (id) ON DELETE CASCADE,
  version INTEGER NOT NULL,
  file TEXT NOT NULL,
  url TEXT NOT NULL,
  media_type TEXT NOT NULL,
  size INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (artefact_id, version)
) STRICT, WITHOUT ROWID;
