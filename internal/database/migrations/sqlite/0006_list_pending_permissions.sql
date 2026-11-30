-- A session waits for several questions at once, one per parallel tool call. pending_permissions
-- holds hubloo.v1.PermissionRequest messages one after the other, each prefixed by its length as a
-- varint, and is NULL when no question waits. The single question of pending_permission is not
-- carried over: it belonged to a runner that stopped with the service.
ALTER TABLE sessions DROP COLUMN pending_permission;

ALTER TABLE sessions ADD COLUMN pending_permissions BLOB;
