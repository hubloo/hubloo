-- A row taken out of a search index is erased from its pages rather than only marked deleted, so
-- that the text of a deleted session does not linger in the file.
INSERT INTO sessions_search (sessions_search, rank) VALUES ('secure-delete', 1);

INSERT INTO items_search (items_search, rank) VALUES ('secure-delete', 1);

INSERT INTO session_paths_search (session_paths_search, rank) VALUES ('secure-delete', 1);
