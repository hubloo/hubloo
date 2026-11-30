-- Indexes the prefixes of 2 and 3 characters in both search indexes too: the search
-- matches the last word of a query as the beginning of a word while the user types, which without
-- them reads every word of the index that begins the same way. FTS5 cannot change the options of
-- a table, so both are created anew, with their triggers, and rebuilt from their tables.
DROP TRIGGER sessions_search_insert;
DROP TRIGGER sessions_search_delete;
DROP TRIGGER sessions_search_update;
DROP TRIGGER items_search_insert;
DROP TRIGGER items_search_delete;
DROP TRIGGER items_search_update;
DROP TABLE sessions_search;
DROP TABLE items_search;

CREATE VIRTUAL TABLE sessions_search USING fts5 (
  title,
  user_id UNINDEXED,
  content = 'sessions',
  content_rowid = 'rid',
  tokenize = 'unicode61 remove_diacritics 2',
  prefix = '2 3'
);

CREATE TRIGGER sessions_search_insert AFTER INSERT ON sessions BEGIN
  INSERT INTO sessions_search (rowid, title, user_id) VALUES (new.rid, new.title, new.user_id);
END;

CREATE TRIGGER sessions_search_delete AFTER DELETE ON sessions BEGIN
  INSERT INTO sessions_search (sessions_search, rowid, title, user_id)
    VALUES ('delete', old.rid, old.title, old.user_id);
END;

CREATE TRIGGER sessions_search_update AFTER UPDATE OF title, user_id ON sessions BEGIN
  INSERT INTO sessions_search (sessions_search, rowid, title, user_id)
    VALUES ('delete', old.rid, old.title, old.user_id);
  INSERT INTO sessions_search (rowid, title, user_id) VALUES (new.rid, new.title, new.user_id);
END;

INSERT INTO sessions_search (sessions_search) VALUES ('rebuild');

CREATE VIRTUAL TABLE items_search USING fts5 (
  text,
  user_id UNINDEXED,
  content = 'items',
  content_rowid = 'rid',
  tokenize = 'unicode61 remove_diacritics 2',
  prefix = '2 3'
);

CREATE TRIGGER items_search_insert AFTER INSERT ON items BEGIN
  INSERT INTO items_search (rowid, text, user_id) VALUES (new.rid, new.text, new.user_id);
END;

CREATE TRIGGER items_search_delete AFTER DELETE ON items BEGIN
  INSERT INTO items_search (items_search, rowid, text, user_id)
    VALUES ('delete', old.rid, old.text, old.user_id);
END;

CREATE TRIGGER items_search_update AFTER UPDATE OF text, user_id ON items BEGIN
  INSERT INTO items_search (items_search, rowid, text, user_id)
    VALUES ('delete', old.rid, old.text, old.user_id);
  INSERT INTO items_search (rowid, text, user_id) VALUES (new.rid, new.text, new.user_id);
END;

INSERT INTO items_search (items_search) VALUES ('rebuild');
