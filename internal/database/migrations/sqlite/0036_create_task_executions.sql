-- The executions of the tasks: mode is the TaskExecutionMode, state the TaskExecutionState, and
-- session_id the session that drives it, empty until it is opened. blocked is why that session cannot
-- go on, 0 while it does.
CREATE TABLE task_executions (
  id TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users (id),
  task_id TEXT NOT NULL REFERENCES tasks (id) ON DELETE CASCADE,
  mode INTEGER NOT NULL,
  state INTEGER NOT NULL,
  session_id TEXT NOT NULL,
  briefed INTEGER NOT NULL,
  blocked INTEGER NOT NULL,
  archived INTEGER NOT NULL,
  created_at INTEGER NOT NULL
) STRICT;

CREATE INDEX task_executions_by_task ON task_executions (task_id, created_at);
CREATE INDEX task_executions_by_session ON task_executions (session_id);

-- A task has one execution at a time: 3 is the state of one that ended.
CREATE UNIQUE INDEX task_executions_open ON task_executions (task_id) WHERE state <> 3;

-- Where the agents of an execution work, a row per project: folder is the folder of the user, the rest
-- its worksite, whose provider is empty when the agents work in the folder itself.
CREATE TABLE task_execution_sites (
  execution_id TEXT NOT NULL REFERENCES task_executions (id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  project TEXT NOT NULL,
  folder TEXT NOT NULL,
  provider TEXT NOT NULL,
  name TEXT NOT NULL,
  repository TEXT NOT NULL,
  dir TEXT NOT NULL,
  branch TEXT NOT NULL,
  PRIMARY KEY (execution_id, project)
) STRICT, WITHOUT ROWID;

-- The sub-tasks an execution took in, where each stands, the session that does it, and what the
-- session that drives the execution was last told of it.
CREATE TABLE task_execution_subtasks (
  execution_id TEXT NOT NULL REFERENCES task_executions (id) ON DELETE CASCADE,
  task_id TEXT NOT NULL REFERENCES tasks (id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  state INTEGER NOT NULL,
  session_id TEXT NOT NULL,
  note TEXT NOT NULL,
  told INTEGER NOT NULL,
  blocked INTEGER NOT NULL,
  PRIMARY KEY (execution_id, task_id)
) STRICT, WITHOUT ROWID;

CREATE INDEX task_execution_subtasks_by_task ON task_execution_subtasks (task_id);
CREATE INDEX task_execution_subtasks_by_session ON task_execution_subtasks (session_id);

-- The reviews of the pull requests of the task, and whether each pull request was merged.
CREATE TABLE task_execution_reviews (
  execution_id TEXT NOT NULL REFERENCES task_executions (id) ON DELETE CASCADE,
  url TEXT NOT NULL,
  position INTEGER NOT NULL,
  repository TEXT NOT NULL,
  session_id TEXT NOT NULL,
  state INTEGER NOT NULL,
  merged INTEGER NOT NULL,
  PRIMARY KEY (execution_id, url)
) STRICT, WITHOUT ROWID;

CREATE INDEX task_execution_reviews_by_session ON task_execution_reviews (session_id);

-- The messages between the sessions of a task; from_session_id is empty for one of the service. waits
-- keeps a message until the user writes to the session it is for.
CREATE TABLE task_messages (
  id TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users (id),
  task_id TEXT NOT NULL REFERENCES tasks (id) ON DELETE CASCADE,
  from_session_id TEXT NOT NULL,
  from_name TEXT NOT NULL,
  to_session_id TEXT NOT NULL,
  text TEXT NOT NULL,
  waits INTEGER NOT NULL,
  delivered INTEGER NOT NULL,
  created_at INTEGER NOT NULL
) STRICT;

CREATE INDEX task_messages_by_task ON task_messages (task_id, created_at);
CREATE INDEX task_messages_undelivered ON task_messages (user_id, created_at) WHERE delivered = 0;
