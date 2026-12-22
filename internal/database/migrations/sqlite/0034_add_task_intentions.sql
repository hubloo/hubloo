-- The intention of a task is its document, in Markdown, empty without one. revision counts the changes
-- of what the task says, its title, its description, its intention and the texts of its criteria, so
-- that an agent never writes over a text it did not read.
ALTER TABLE tasks ADD COLUMN intention TEXT NOT NULL DEFAULT '';
ALTER TABLE tasks ADD COLUMN revision INTEGER NOT NULL DEFAULT 1;

-- The lines of what the intention of a task wants (wanted is 1) and of what it does not (0), in the
-- order of position.
CREATE TABLE task_points (
  task_id TEXT NOT NULL REFERENCES tasks (id) ON DELETE CASCADE,
  wanted INTEGER NOT NULL,
  position INTEGER NOT NULL,
  text TEXT NOT NULL,
  PRIMARY KEY (task_id, wanted, position)
) STRICT, WITHOUT ROWID;

-- The artefact that proves a criterion; NULL for one a person ticked, or that is not met.
ALTER TABLE task_criteria ADD COLUMN proof_artefact_id TEXT REFERENCES task_artefacts (id) ON DELETE SET NULL;

CREATE INDEX task_criteria_by_proof ON task_criteria (proof_artefact_id) WHERE proof_artefact_id IS NOT NULL;

-- The pull requests made for each task, in the order they were recorded.
CREATE TABLE task_pull_requests (
  task_id TEXT NOT NULL REFERENCES tasks (id) ON DELETE CASCADE,
  repository TEXT NOT NULL,
  number INTEGER NOT NULL,
  title TEXT NOT NULL,
  url TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (task_id, repository, number)
) STRICT, WITHOUT ROWID;
