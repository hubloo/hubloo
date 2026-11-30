package sqlite

import (
	"errors"

	"github.com/ncruces/go-sqlite3"
)

// IsUniqueViolation tells whether err comes from a write that broke a unique or primary key
// constraint, which the repositories turn into their own errors.
func IsUniqueViolation(err error) bool {
	return errors.Is(err, sqlite3.CONSTRAINT_UNIQUE) || errors.Is(err, sqlite3.CONSTRAINT_PRIMARYKEY)
}

// IsForeignKeyViolation tells whether err comes from a write that pointed at a missing row.
func IsForeignKeyViolation(err error) bool {
	return errors.Is(err, sqlite3.CONSTRAINT_FOREIGNKEY)
}
