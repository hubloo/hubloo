-- Where the agent of the session works when a provider prepared a folder for it, such as an
-- environment of Colony: an encoded Worksite; NULL when it works in the folder of the session.
ALTER TABLE sessions ADD COLUMN worksite BLOB;
