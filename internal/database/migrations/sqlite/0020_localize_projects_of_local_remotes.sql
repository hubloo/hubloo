-- A remote names a project only when it is a hosting server. A project known by a remote that is a
-- path (a local path, a file:// URL), a remote helper (ext::…, kept as "ext/:…") or text holding
-- a space becomes the local project of its folder, named after it as a new one would be. Where the
-- folder already has its local project, or another such project of the folder was changed later,
-- it goes: sessions find their project by their folder, so none points at it.
CREATE TEMP TABLE local_remote_projects AS
  SELECT id, user_id, folder, updated_at FROM projects
  WHERE remote <> ''
    AND (
      remote LIKE '/%'
      OR remote LIKE '.%'
      OR substr(remote, instr(remote, '/') + 1, 1) = ':'
      OR remote GLOB '*[' || char(9, 10, 13, 32) || ']*'
    );

DELETE FROM projects WHERE id IN (
  SELECT l.id FROM local_remote_projects l
  WHERE EXISTS (
      SELECT 1 FROM projects p WHERE p.user_id = l.user_id AND p.remote = '' AND p.folder = l.folder
    )
    OR EXISTS (
      SELECT 1 FROM local_remote_projects o
      WHERE o.user_id = l.user_id AND o.folder = l.folder
        AND (o.updated_at > l.updated_at OR (o.updated_at = l.updated_at AND o.id > l.id))
    )
);

UPDATE projects
SET remote = '', name = replace(folder, rtrim(folder, replace(folder, '/', '')), '')
WHERE id IN (SELECT id FROM local_remote_projects);

DROP TABLE local_remote_projects;
