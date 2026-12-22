// Package store groups the writes of several repositories into one unit of work: an item and the
// event that announces it land together, or neither does.
package store

import (
	"context"
	"errors"

	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/command"
	"github.com/hubloo/hubloo/internal/event"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskrun"
)

// Tx gives the repositories of a unit of work: everything they read and write belongs to it.
type Tx interface {
	// Sessions returns the sessions of the unit of work.
	Sessions() session.SessionRepository
	// Items returns the items of the unit of work.
	Items() item.ItemRepository
	// Events returns the events of the unit of work.
	Events() event.EventLog
	// ReadCursors returns the read cursors of the unit of work.
	ReadCursors() session.ReadCursorRepository
	// Commands returns the commands of the unit of work.
	Commands() command.CommandLog
	// Imports returns the states of the imports of the history of the unit of work.
	Imports() history.ImportRepository
	// Cards returns the cards of the unit of work.
	Cards() card.Repository
	// Tasks returns the spaces and the tasks of the unit of work.
	Tasks() task.Repository
	// Executions returns the executions of the tasks of the unit of work.
	Executions() taskrun.Repository
}

// ErrNested is returned when a unit of work is asked for inside another one, or when a repository
// outside the unit of work is used inside it: either would wait for the transaction of the unit
// of work, which waits for fn.
var ErrNested = errors.New("STORE_NESTED")

// Store runs units of work.
type Store interface {
	// WithTx runs fn in a unit of work, kept when fn returns nil and undone, with the error of fn,
	// when it fails or panics. fn uses only the repositories of tx, with the ctx it is given, which
	// marks the unit of work: WithTx and the repositories outside the unit of work refuse that ctx
	// with ErrNested. When the unit of work is undone, the records fn gave the repositories get
	// back what the repositories set in them (identifiers, positions, sequences, times), so that a
	// retry can give the same records again. The repositories of tx must not be used once fn has
	// returned.
	WithTx(ctx context.Context, fn func(ctx context.Context, tx Tx) error) error
	// Read runs fn in a unit of work that only reads: it sees one state of the store, as WithTx,
	// without holding back the writers, and its repositories refuse to write. The rules of the ctx
	// of WithTx apply.
	Read(ctx context.Context, fn func(ctx context.Context, tx Tx) error) error
}

type unitKey struct{}

// ContextInTx returns ctx marked as running inside a unit of work.
func ContextInTx(ctx context.Context) context.Context {
	return context.WithValue(ctx, unitKey{}, true)
}

// InTx tells whether ctx runs inside a unit of work.
func InTx(ctx context.Context) bool {
	inside, _ := ctx.Value(unitKey{}).(bool)
	return inside
}

// Outside returns ErrNested when ctx runs inside a unit of work: the repositories that work
// outside units of work call it first.
func Outside(ctx context.Context) error {
	if InTx(ctx) {
		return ErrNested
	}
	return nil
}
