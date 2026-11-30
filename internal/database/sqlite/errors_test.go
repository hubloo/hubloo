package sqlite_test

import (
	"errors"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/database/sqlite"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
)

func TestViolationsAreToldApart(t *testing.T) {
	db := sqlitetest.Open(t)
	_, err := db.ExecContext(t.Context(), "INSERT INTO users (id, name, created_at) VALUES ('usr_1', 'a', 0)")
	require.NoError(t, err)

	_, duplicate := db.ExecContext(t.Context(), "INSERT INTO users (id, name, created_at) VALUES ('usr_1', 'b', 0)")
	_, orphan := db.ExecContext(t.Context(),
		"INSERT INTO events (user_id, seq, time, payload) VALUES ('usr_missing', 1, 0, x'')")

	assert.True(t, sqlite.IsUniqueViolation(duplicate))
	assert.False(t, sqlite.IsForeignKeyViolation(duplicate))
	assert.True(t, sqlite.IsForeignKeyViolation(orphan))
	assert.False(t, sqlite.IsUniqueViolation(orphan))
	assert.False(t, sqlite.IsUniqueViolation(errors.New("other")))
}
