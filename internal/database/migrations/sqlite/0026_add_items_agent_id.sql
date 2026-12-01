-- The agent each item belongs to, '' for the session's own agent, as its content says: a page of
-- the items of one agent reads them from items_by_agent, rather than skip the items of the others,
-- which an imported conversation stores all after those of the session's own agent.
ALTER TABLE items ADD COLUMN agent_id TEXT NOT NULL DEFAULT '';

CREATE INDEX items_by_agent ON items (session_id, agent_id, position);

-- The sessions whose items were stored before their agent was kept, which the service reads in the
-- background to fill it, then removes from here; their pages of one agent are read without the
-- index meanwhile. The agent lives in the encoded items, which SQL reads only item by item, through
-- the item_agent function of the connection: filling the column here would rewrite every item in
-- one transaction, before the service listens.
CREATE TABLE items_agent_pending (
  session_id TEXT NOT NULL PRIMARY KEY,
  user_id TEXT NOT NULL,
  FOREIGN KEY (session_id, user_id) REFERENCES sessions (id, user_id) ON DELETE CASCADE
) STRICT, WITHOUT ROWID;

INSERT INTO items_agent_pending (session_id, user_id)
  SELECT s.id, s.user_id FROM sessions s WHERE EXISTS (SELECT 1 FROM items i WHERE i.session_id = s.id);
