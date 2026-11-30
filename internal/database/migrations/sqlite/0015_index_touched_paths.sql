-- The files the agent of each session read or changed, one row per session and path, which the
-- item repository adds as it stores the tool calls, and their full-text index. A path inside the
-- folder of the session is relative to it. rid is the stable rowid the index points at, growing
-- with time, so the search takes the most recent paths first. A path belongs to a session of its
-- own user, which the foreign key on (session_id, user_id) enforces.
CREATE TABLE session_paths (
  rid INTEGER PRIMARY KEY,
  session_id TEXT NOT NULL,
  user_id TEXT NOT NULL,
  path TEXT NOT NULL,
  UNIQUE (session_id, path),
  FOREIGN KEY (session_id, user_id) REFERENCES sessions (id, user_id) ON DELETE CASCADE
) STRICT;

CREATE VIRTUAL TABLE session_paths_search USING fts5 (
  path,
  user_id UNINDEXED,
  content = 'session_paths',
  content_rowid = 'rid',
  tokenize = 'unicode61 remove_diacritics 2',
  prefix = '2 3'
);

CREATE TRIGGER session_paths_search_insert AFTER INSERT ON session_paths BEGIN
  INSERT INTO session_paths_search (rowid, path, user_id) VALUES (new.rid, new.path, new.user_id);
END;

CREATE TRIGGER session_paths_search_delete AFTER DELETE ON session_paths BEGIN
  INSERT INTO session_paths_search (session_paths_search, rowid, path, user_id)
    VALUES ('delete', old.rid, old.path, old.user_id);
END;

-- The sessions stored before their paths were kept, whose items the service reads once to find
-- them, then removes from here. The paths live in the encoded items, out of reach of SQL.
CREATE TABLE session_paths_pending (
  session_id TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL,
  FOREIGN KEY (session_id, user_id) REFERENCES sessions (id, user_id) ON DELETE CASCADE
) STRICT, WITHOUT ROWID;

INSERT INTO session_paths_pending (session_id, user_id)
  SELECT s.id, s.user_id FROM sessions s WHERE EXISTS (SELECT 1 FROM items i WHERE i.session_id = s.id);

-- The names of the projects. The index holds its own copy of each name: a project has no stable
-- rowid for an external content index to point at, and a name is a few characters.
CREATE VIRTUAL TABLE projects_search USING fts5 (
  name,
  project_id UNINDEXED,
  user_id UNINDEXED,
  tokenize = 'unicode61 remove_diacritics 2',
  prefix = '2 3'
);

CREATE TRIGGER projects_search_insert AFTER INSERT ON projects BEGIN
  INSERT INTO projects_search (name, project_id, user_id) VALUES (new.name, new.id, new.user_id);
END;

CREATE TRIGGER projects_search_delete AFTER DELETE ON projects BEGIN
  DELETE FROM projects_search WHERE project_id = old.id;
END;

CREATE TRIGGER projects_search_update AFTER UPDATE OF name, user_id ON projects BEGIN
  DELETE FROM projects_search WHERE project_id = old.id;
  INSERT INTO projects_search (name, project_id, user_id) VALUES (new.name, new.id, new.user_id);
END;

INSERT INTO projects_search (name, project_id, user_id) SELECT name, id, user_id FROM projects;

-- The sessions of a project are those working in its folder or below, which the search finds as a
-- range of folders of the user.
CREATE INDEX sessions_by_cwd ON sessions (user_id, cwd);
