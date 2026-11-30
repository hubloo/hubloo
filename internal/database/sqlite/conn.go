package sqlite

import (
	"context"
	"database/sql"
	"fmt"
)

// Conn is what a repository runs its statements on: the database itself (*sql.DB), or the
// transaction of a unit of work (*sql.Tx), whose writes land together.
type Conn interface {
	ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error)
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
}

// InTx runs fn in a transaction: a new one, committed when fn succeeds, on a *sql.DB; the
// transaction itself on any other Conn, left to its owner to commit or roll back.
func InTx(ctx context.Context, conn Conn, fn func(Conn) error) error {
	db, ok := conn.(*sql.DB)
	if !ok {
		return fn(conn)
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin: %w", err)
	}
	defer func() { _ = tx.Rollback() }()
	if err := fn(tx); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit: %w", err)
	}
	return nil
}
