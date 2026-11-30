-- The settings of each user on this machine: the import of the history. import_existing asks for
-- the conversations already in the history, and existing_imported_at records when an import of
-- them last went through to the end, 0 for never; auto_import follows the new ones. A user without
-- a row has the defaults: nothing existing imported, the new conversations followed.
CREATE TABLE machine_user_settings (
  user_id TEXT NOT NULL PRIMARY KEY REFERENCES users (id),
  import_existing INTEGER NOT NULL,
  auto_import INTEGER NOT NULL,
  existing_imported_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
) STRICT;
