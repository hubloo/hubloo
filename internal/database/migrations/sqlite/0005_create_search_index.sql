-- The full-text index of the session titles and of the text of the items. Both are external
-- content indexes, reading the text from their table so it is never stored twice, and carry the
-- user of each row so a search never leaves its user. The triggers keep them up to date in the
-- transaction of each write.
CREATE VIRTUAL TABLE sessions_search USING fts5 (
  title,
  user_id UNINDEXED,
  content = 'sessions',
  content_rowid = 'rid',
  tokenize = 'unicode61 remove_diacritics 2'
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

CREATE VIRTUAL TABLE items_search USING fts5 (
  text,
  user_id UNINDEXED,
  content = 'items',
  content_rowid = 'rid',
  tokenize = 'unicode61 remove_diacritics 2'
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
